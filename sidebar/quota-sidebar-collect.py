#!/usr/bin/env python3
"""额度侧栏的后台:全机只跑一份,每 2 秒把整幅画面写成文件,各窗口的侧栏照着显示。

- 额度只读状态栏已有的缓存,不查接口。
- 要你管的对话读 Claude 自己记的会话状态,不加钩子、不耗额度,不读对话内容。
- 延迟每分钟测一次:ping 本机配置里写的两台机器(北京、另一台),对 Cloudflare 一问一答。
- 所有侧栏都关掉后自己退出(侧栏运行时对 readers 文件持共享锁,拿得到独占锁就说明没人看了)。
用法:quota-sidebar-collect.py <运行目录>    常驻
     quota-sidebar-collect.py --once       打印一幅就退出(测试用,不测延迟)
     quota-sidebar-collect.py --json <运行目录>  打印一次接口内容就退出(没有侧栏开着时由 quota-sidebar status 调用)
测试用环境变量:TMUX_CLAUDE_DIR、TMUX_CODEX_STATE_DIR、TMUX_AGY_STATE_DIR、TMUX_CLAUDE_NOW(与状态栏脚本同名同义)。
"""

import collections
import datetime
import fcntl
import http.client
import os
import json
import re
import socket
import subprocess
import sys
import threading
import time
import traceback
import unicodedata
import zlib

HOME = os.path.expanduser("~")
CLAUDE_DIR = os.environ.get("TMUX_CLAUDE_DIR") or f"{HOME}/.claude"
CODEX_DIR = os.environ.get("TMUX_CODEX_STATE_DIR") or f"{HOME}/.local/state/tmux-codex-quota"
AGY_DIR = os.environ.get("TMUX_AGY_STATE_DIR") or f"{HOME}/.local/state/tmux-agy-quota"
CONF = f"{CLAUDE_DIR}/tmuxline.conf"
SESSIONS = os.environ.get("QUOTA_SIDEBAR_SESSIONS") or f"{HOME}/.claude/sessions"

W = 14   # 边框里面的宽度,quota-sidebar.sh 的 W 是连边框的 16;14 = 7 天每天两个点
TICK, NET_EVERY = 6, 60
HOUR, DAY = 3600, 86400
RESET = "\033[0m"
TEXT, MUTED, DIM, LINE = "#cdd6f4", "#7f849c", "#6c7086", "#585b70"   # LINE 与 quota-sidebar.sh 的边框同色
DOT = "#585b70"
GREEN, YELLOW, RED = "#a6c98b", "#e4b35e", "#df8896"
BLUE = "#89b4fa"   # 在干活的点,与 quota-sidebar.sh 里闪的那个同色
CLAUDE, CODEX, AGY = "#fab387", "#89b4fa", "#cba6f7"   # AGY 用紫色,与底部一致;绿色只留给「正常」

SIGNAL = "\U000f08bf\U000f08bc\U000f08bd\U000f08be"   # 信号塔:空、1 格、2 格、3 格
WORLD = {"CF": ("www.cloudflare.com", "/cdn-cgi/trace")}

DEFAULTS = {
    "TIMEZONE": "UTC", "USED_YELLOW": 50, "USED_RED": 80, "STALE_DIM": 1800,
    "SIDEBAR_CLAUDE": "Claude", "SIDEBAR_CODEX": "Codex", "SIDEBAR_CODEX2": "Codex 2", "SIDEBAR_AGY": "AGY",
    "SIDEBAR_PING": "", "SIDEBAR_PING2": "",
}


def load_conf():
    conf = dict(DEFAULTS)
    try:
        with open(CONF, encoding="utf-8") as f:
            for line in f:
                key, sep, value = line.split("#", 1)[0].partition("=")
                key, value = key.strip(), value.strip()
                if not sep or key not in conf:
                    continue
                if isinstance(conf[key], int):
                    if re.fullmatch(r"0|[1-9][0-9]{0,5}", value):
                        conf[key] = int(value)
                elif value or key.startswith("SIDEBAR_PING"):
                    conf[key] = "".join(ch for ch in value if ch.isprintable())[:40]
    except (OSError, UnicodeDecodeError):
        pass
    for key in ("SIDEBAR_PING", "SIDEBAR_PING2"):
        if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9.:-]*", conf[key]):
            conf[key] = ""
    return conf


def ping_hosts(conf):
    """侧栏上的名字 → 要 ping 的机器。第一台固定叫 BJ,第二台用主机名的前 4 个字。"""
    hosts = {conf["SIDEBAR_PING2"][:4]: conf["SIDEBAR_PING2"], "BJ": conf["SIDEBAR_PING"]}
    return {name: hosts[name] for name in sorted(hosts, key=lambda x: x != "BJ") if hosts[name]}


def printable(text):
    return "".join(ch for ch in text if ch.isprintable())


# ---------- 排版 ----------

def bold(text):
    return "\033[1m" + text


def c(color, text):
    r, g, b = (int(color[i:i + 2], 16) for i in (1, 3, 5))
    return f"\033[38;2;{r};{g};{b}m{text}{RESET}"


def width(text):
    plain = re.sub(r"\033\[[0-9;]*m", "", text)
    return sum(0 if unicodedata.combining(ch) else 2 if unicodedata.east_asian_width(ch) in "WF" else 1 for ch in plain)


def ends(left, right=""):
    return left + " " * max(0, W - width(left) - width(right)) + right


def cut(text, room):
    while width(text) > room:
        text = text[:-1]
    return text


def percent(value):
    """图标后面的百分比。到三位数时多留一个空格,免得数字贴着图标、把图标挤小。"""
    value = max(0, min(999, value))
    return f"{value:3d}%" if value < 100 else f" {value}%"


def level(value, yellow, red, base=GREEN):
    return RED if value >= red else YELLOW if value >= yellow else base


def pie(p):
    return "\U000f0130" if p <= 1 else chr(0xF0A9E + max(0, min(7, round(p / 12.5) - 1)))


def ago(seconds):
    seconds = max(0, seconds)
    if seconds < 3600:
        return f"{seconds // 60}m前"
    return f"{seconds // 3600}h前" if seconds < DAY else f"{seconds // DAY}d前"


# ---------- 额度 ----------

def read_row(path, columns):
    """读一行缓存,补齐列;没有文件或时刻不对返回 None。"""
    try:
        with open(path, encoding="utf-8") as f:
            cells = f.readline().split()
    except (OSError, UnicodeDecodeError):
        return None
    if not cells or not re.fullmatch(r"[0-9]{1,12}", cells[0]):
        return None
    row = []
    for cell in cells[:columns]:
        cell = cell.split(".")[0]
        row.append(int(cell) if re.fullmatch(r"[0-9]{1,12}", cell) else None)
    return row + [None] * (columns - len(row))


# 一条限额:id 给接口用;label 标尺开头的字;used 已用%;reset 重置时刻;span 窗口长度;number 单独写一行数字;show 侧栏上画不画。
# 账号有几条限额就给几条,加一种限额只要在 accounts 里多给一条。
Limit = collections.namedtuple("Limit", "id label used reset span number show")
Account = collections.namedtuple("Account", "id name color ts limits")   # ts 为 None 表示没数据


def limit(id_, label, used, reset, now, span, number=True, show=True):
    if reset is not None and reset - now > 8 * DAY:   # 离谱的时刻当作缺失
        reset = None
    return Limit(id_, label, used, reset, span, number, show)


def accounts(conf, now):
    out = []

    def add(id_, name, color, row, limits):
        if row is None or not -300 < now - row[0] <= DAY:   # 太旧,或时刻在将来(时钟乱过、文件写坏)
            out.append(Account(id_, name, color, None, []))
        else:
            out.append(Account(id_, name, color, row[0], [x for x in limits if x.used is not None]))

    api = read_row(f"{CLAUDE_DIR}/tmux-claude-usage-api.dat", 11)
    old = read_row(f"{CLAUDE_DIR}/tmux-claude-usage.dat", 5)
    row = api
    if old and (api is None or (now - api[0] > 900 and old[0] > api[0])):   # 接口数据过期时用 Claude 自己写的那份,取较新的
        row = old + [None] * 6
    r = row or [0] + [None] * 10
    add("claude", conf["SIDEBAR_CLAUDE"], CLAUDE, row, [
        limit("5h", "5", *r[1:3], now, 5 * HOUR), limit("7d", "7", *r[3:5], now, 7 * DAY),
        limit("7d_fable", "F", *r[5:7], now, 7 * DAY, number=False)])

    for id_, name, folder, home in (("codex", conf["SIDEBAR_CODEX"], CODEX_DIR, ".codex"),
                                    ("codex2", conf["SIDEBAR_CODEX2"], CODEX_DIR + "-2", ".codex-2")):
        row = read_row(f"{folder}/tmux-codex-usage.dat", 7)
        if row is None and not os.path.exists(f"{HOME}/{home}/auth.json"):
            continue   # 这台机器没登录这个账号
        r = row or [0] + [None] * 6
        h5 = r[1:3]
        if h5[0] is not None and h5 == r[3:5]:   # 老数据把 7 天误写成 5 小时,与状态栏同样处理
            h5 = [None, None]
        add(id_, name, CODEX, row, [limit("5h", "5", *h5, now, 5 * HOUR), limit("7d", "7", *r[3:5], now, 7 * DAY)])

    row = read_row(f"{AGY_DIR}/tmux-agy-usage.dat", 15)
    if row or os.path.exists(AGY_DIR):
        r = row or [0] + [None] * 14
        # 三个周额度(3p / Ar / Gm)只画用过的;只有一个就标 7,多个用首字母区分,数字写用得最多的那个
        weeks = [("7d_3p", "3", r[3], r[4]), ("7d_ar", "A", r[5], r[6]), ("7d_gm", "G", r[7], r[8])]
        used = [w for w in weeks if w[2] and w[3] is not None]
        top = max(used, key=lambda w: (w[3] > now, w[2]), default=None)
        add("agy", conf["SIDEBAR_AGY"], AGY, row, [limit("5h", "5", *r[1:3], now, 5 * HOUR)] + [
            limit(w[0], w[1] if len(used) > 1 else "7", w[2], w[3], now, 7 * DAY, w is top, w in used) for w in weeks])
    return out


def left_text(reset, now):
    """5 小时额度:离重置还有多久。"""
    minutes = max(1, (reset - now + 30) // 60)
    return f"{minutes}m" if minutes < 60 else f"{minutes // 60}h{minutes % 60}m"


def week_reset(reset, now):
    """周额度:哪天几点重置,同底部状态栏,去掉「周」字和空格。"""
    reset = (reset + 30) // 60 * 60   # 接口给的时刻会差一两秒,四舍五入到整分
    at, today = time.localtime(reset), time.localtime(now)
    days = datetime.date(*at[:3]).toordinal() - datetime.date(*today[:3]).toordinal()
    day = "今" if days == 0 else "明" if days == 1 else "一二三四五六日"[at.tm_wday]
    return day + time.strftime("%H:%M", at)


def track(x, now, color, stale):
    """标尺,铺满一行:粗点 = 已用,细点 = 没用,短竖线 = 现在;第一格写是哪种限额,代替第一个点。
    周限额一天两个点,竖线右边有几个就还剩几个半天。"""
    if x.reset is not None and x.reset <= now:
        return c(DIM, x.label) + c(DOT, "\u00b7" * (W - 1))
    here = None if x.reset is None else max(0, min(W - 1, (x.span - x.reset + now) * W // x.span))
    out = ""
    for i in range(W):
        full = (i + 0.5) * 100 / W <= x.used
        shade = (MUTED if stale else TEXT) if i == here else (DIM if stale else color) if full else MUTED if i == 0 else DOT
        out += c(shade, x.label if i == 0 else "\u2223" if i == here else "\u2022" if full else "\u00b7")
    return out


def used_text(used, color, stale, conf):
    shown = DIM if stale else level(used, conf["USED_YELLOW"], conf["USED_RED"])
    return c(DIM if stale else color, pie(used)) + c(shown, percent(used))


def quota_line(x, now, color, stale, conf):
    if x.reset is not None and x.reset <= now:
        return ends(c(DIM, "\U000f0130  --"), c(DIM, "已重置"))
    if x.reset is None:
        when = "--"
    else:
        when = week_reset(x.reset, now) if x.span > DAY else left_text(x.reset, now)
    return ends(used_text(x.used, color, stale, conf), c(DIM if stale else MUTED, when))


class Block(list):
    """一个账号的几行;tracks = 最后几行是标尺,矮的时候可以去掉。"""

    def __init__(self, lines, tracks=0):
        super().__init__(lines)
        self.tracks = tracks


def quota_blocks(conf, people, now):
    blocks = []
    for _, name, color, ts, limits in people:
        limits = [x for x in limits if x.show]
        left, _, right = name.partition(" ")
        if ts is None:
            blocks.append(Block([ends(bold(c(DIM, cut(left, W - 7))), c(RED, "没数据"))]))
            continue
        gap = max(0, now - ts)
        stale = gap > conf["STALE_DIM"]
        # 名字太长先截右边的套餐,名字至少留 7 格;旧数的「多久前」不截
        note = ago(gap) if stale else cut(right, W - 1 - min(width(left), 7))
        title = ends(bold(c(DIM if stale else color, cut(left, W - width(note) - (1 if note else 0)))),
                     c(YELLOW if stale else MUTED, note))
        blocks.append(Block([title] + [quota_line(x, now, color, stale, conf) for x in limits if x.number]
                            + [track(x, now, color, stale) for x in limits], len(limits)))
    return blocks


# ---------- 机器和网络 ----------

class Machine:
    def __init__(self):
        self.cpu_prev = self.cpu_now()
        self.io_prev = self.io_now()
        self.now = 0, 0, None, 0, None   # 处理器%、内存%、等硬盘%、硬盘空间%、温度
        self.net = {}       # 名字 → 毫秒;False 不通;没有这个名字 = 还没测完
        self.link = {}      # ping 的那几台,名字 → True 走 Tailscale 直连,False 走 Tailscale 绕中转,None 或没有 = 不走 Tailscale
        self.history = {}   # 名字 → 最近 10 次各成功了几成
        self.net_at = 0
        self.net_thread = None

    @staticmethod
    def cpu_now():
        with open("/proc/stat") as f:
            v = [int(x) for x in f.readline().split()[1:9]]
        return sum(v), v[3] + v[4]

    def cpu(self):
        total, idle = self.cpu_now()
        dt, di = total - self.cpu_prev[0], idle - self.cpu_prev[1]
        if dt <= 0:
            return 0
        self.cpu_prev = total, idle
        return max(0, min(100, round((dt - di) * 100 / dt)))

    @staticmethod
    def io_now():
        """有程序在干等硬盘的累计微秒数(内核 4.20 起有);没有就 None。"""
        try:
            with open("/proc/pressure/io") as f:
                return time.monotonic(), int(re.search(r"^some .*total=(\d+)", f.read(), re.M).group(1))
        except (OSError, AttributeError, ValueError):
            return None

    def io_wait(self):
        prev, self.io_prev = self.io_prev, self.io_now()
        if not prev or not self.io_prev or self.io_prev[0] <= prev[0]:
            return None
        return max(0, min(100, round((self.io_prev[1] - prev[1]) / (self.io_prev[0] - prev[0]) / 10000)))

    @staticmethod
    def memory():
        info = {}
        with open("/proc/meminfo") as f:
            for line in f:
                k, v = line.split(":")
                info[k] = int(v.split()[0])
        return round((info["MemTotal"] - info["MemAvailable"]) * 100 / info["MemTotal"])

    @staticmethod
    def disk():
        s = os.statvfs("/")
        used = s.f_blocks - s.f_bfree
        return round(used * 100 / (used + s.f_bavail))   # 与 df 相同

    @staticmethod
    def temperature():
        for path in ("/sys/class/hwmon/hwmon0/temp1_input", "/sys/class/thermal/thermal_zone0/temp"):
            try:
                with open(path) as f:
                    return round(int(f.read()) / 1000)
            except (OSError, ValueError):
                continue
        return None

    @staticmethod
    def ping(host):
        """ping 三次,返回 (平均毫秒或 False, 通了几成)。"""
        try:
            out = subprocess.run(["ping", "-n", "-q", "-c", "3", "-W", "2", host], capture_output=True,
                                 text=True, timeout=12, env={**os.environ, "LC_ALL": "C"}).stdout
        except (OSError, subprocess.SubprocessError):
            return False, 0
        avg = re.search(r"= [\d.]+/([\d.]+)/", out)
        loss = re.search(r"([\d.]+)% packet loss", out)
        if not avg or not loss:
            return False, 0
        return max(1, round(float(avg.group(1)))), 1 - float(loss.group(1)) / 100

    @staticmethod
    def ask(host, path):
        """一问一答两次,取较快的(不量建连接,原因见 README.md 的调研结论)。"""
        conn = http.client.HTTPSConnection(host, timeout=4)
        times = []
        try:
            conn.connect()
            for _ in range(2):
                start = time.monotonic()
                conn.request("GET", path, headers={"User-Agent": "quota-sidebar"})
                conn.getresponse().read()
                times.append((time.monotonic() - start) * 1000)
        except (OSError, http.client.HTTPException):
            pass
        finally:
            conn.close()
        return (max(1, round(min(times))) if times else False), len(times) / 2

    @staticmethod
    def tailscale_link(host):
        """问本机的 Tailscale:直连返回 True,绕中转返回 False,不走 Tailscale 或问不到返回 None。"""
        try:
            ip = socket.gethostbyname(host)
            out = subprocess.run(["tailscale", "status", "--json"], capture_output=True, text=True, timeout=5).stdout
            for peer in (json.loads(out).get("Peer") or {}).values():
                if ip in (peer.get("TailscaleIPs") or []):
                    return bool(peer.get("CurAddr"))
        except (OSError, ValueError, AttributeError, subprocess.SubprocessError):
            pass
        return None

    def measure_net(self, hosts):
        def run(name, measure, *args):
            ms, good = measure(*args)
            self.history[name] = (self.history.get(name, []) + [good])[-10:]
            self.net[name] = ms

        targets = [(name, self.ask, *where) for name, where in WORLD.items()]
        targets += [(name, self.ping, host) for name, host in hosts.items()]
        jobs = [threading.Thread(target=run, args=t, daemon=True) for t in targets]
        for job in jobs:
            job.start()
        for job in jobs:
            job.join()
        self.link = {name: self.tailscale_link(host) for name, host in hosts.items()}   # 放在 ping 之后问,这时线路是刚用过的

    def tick_net(self, hosts):
        if time.monotonic() - self.net_at >= NET_EVERY or not self.net_at:
            if self.net_thread is None or not self.net_thread.is_alive():
                self.net_at = time.monotonic()
                self.net_thread = threading.Thread(target=self.measure_net, args=(hosts,), daemon=True)
                self.net_thread.start()

    def net_line(self, name, yellow, red):
        """信号塔看最近 10 次通了几成,数字看这次多快。"""
        ms, past = self.net.get(name), self.history.get(name)
        if not past:
            return ends(c(DIM, SIGNAL[0]) + " " + c(MUTED, name), c(DIM, "…"))
        good = sum(past) / len(past)
        bars = 3 if good >= 0.95 else 2 if good >= 0.7 else 1 if good > 0 else 0
        if ms is False:
            right = c(RED, "断")
        else:
            right = c(level(ms, yellow, red), f"{ms}ms" if ms < 1000 else f"{min(ms, 99900) / 1000:.1f}s")
        mark = c(GREEN if self.link[name] else YELLOW, "\u1d40") if self.link.get(name) is not None else ""
        return ends(c((RED, RED, YELLOW, GREEN)[bars], SIGNAL[bars]) + " " + c(MUTED, name) + mark, right)

    def read(self):
        self.now = self.cpu(), self.memory(), self.io_wait(), self.disk(), self.temperature()

    def lines(self, conf):
        cpu, mem, io, disk, temp = self.now
        t = "  --" if temp is None else percent(temp).replace("%", "°")
        out = [
            # 字体里名叫 memory 的图标画的是处理器,名叫 chip 的像内存条,按画出来的样子用
            ends(c("#89b4fa", "\U000f035b") + c(level(cpu, 80, 90, TEXT), percent(cpu)),
                 c("#cba6f7", "\U000f061a") + c(level(mem, 80, 90, TEXT), percent(mem))),
            # 硬盘:数字是等硬盘的时间,空间快满只让图标变色
            ends(c(level(disk, 80, 90, MUTED), "\U000f02ca") + c(level(io or 0, 20, 50, TEXT), "  --" if io is None else percent(io)),
                 c("#fab387", "\U000f050f") + c(level(temp or 0, 75, 85, TEXT), t)),
        ]
        out += [self.net_line(name, 600, 1000) for name in ping_hosts(conf)]
        out += [self.net_line(name, 200, 800) for name in WORLD]
        return out


# ---------- 要你管的对话 ----------

Pane = collections.namedtuple("Pane", "window session index pane sub_mark subs codex codex_at agy agy_at bar session_name name")
PANE_FORMAT = "P|" + "|".join(("#{window_id}", "#{session_id}", "#{window_index}", "#{pane_id}", "#{@claude_sub_mark}", "#{@claude_subs}",
                               "#{@codex_state}", "#{@codex_since}", "#{@agy_state}", "#{@agy_since}", "#{@quota_sidebar_pane}",
                               "#{s/[|]/ /:session_name}", "#{window_name}"))   # 与 Pane 逐项对应;名字放最后,里面可以有 |
Window = collections.namedtuple("Window", "label name session index")
# state:working 在干活 / background 说完了、后台命令或子代理还在跑 / asking 在问你 / approval 等你批准 / your_turn 说完了轮到你 / unknown
Talk = collections.namedtuple("Talk", "agent id window pane state since seen subagents mark title cwd asked", defaults=[True])   # asked=False:刚打开,还没提过问
SHELL_WAIT = 600   # 说完后后台命令挂满这么久还没停,就当作轮到你(常驻命令一直不会停)


class Attention:
    """读 Claude 自己记的会话状态(~/.claude/sessions/<进程号>.json,官方没写明格式,字段不对就当没有),
    分成:在干活(蓝点闪)、说完了但后台还在跑(蓝点不闪)、在问你、等你批准、说完了轮到你(没看过黄点,看过灰点)。看没看过按 tmux 里有没有切到那个窗口算,记在 <运行目录>/seen.json。"""

    def __init__(self, folder, write=True):
        self.path = f"{folder}/seen.json" if folder else None
        self.write, self.jump, self.panes = write, None, {}
        self.files = self.parsed = 0   # 这个 tmux 里有几份 Claude 会话记录、读懂了几份
        self.heads = {}   # 侧栏分屏 → 所在会话名,写在它的上边框里
        self.seen = {}
        try:
            with open(self.path, encoding="utf-8") as f:
                data = json.load(f)
            self.seen = {str(k): float(v) for k, v in data["seen"].items()}
        except (OSError, ValueError, KeyError, TypeError, AttributeError):
            self.save()
        sock = (os.environ.get("QUOTA_SIDEBAR_TMUX") or os.environ.get("TMUX") or "").split(",")
        self.sock, self.tmux = sock[0], "tmux"
        if len(sock) > 1:   # 用服务端自己的 tmux,同 tmux-claude-age.sh
            exe = f"/proc/{sock[1]}/exe"
            if os.path.exists(exe):
                self.tmux = os.readlink(exe)

    def save(self):
        if self.path and self.write:
            with open(self.path + ".tmp", "w", encoding="utf-8") as f:
                json.dump({"seen": self.seen}, f)
            os.replace(self.path + ".tmp", self.path)

    ok = False   # 这次问到 tmux 了没有;没问到时接口要说「不知道」,不能说成没人在等

    def windows(self):
        """{窗口: (编号, 名字)}、{分屏: 子代理个数上标}、正在看的窗口。
        编号:窗口最多的那个会话用窗口号(Ctrl-a 数字);别的会话按会话名、窗口号排成 Ma…Mm(Ctrl-a Alt-字母),对照写进 <运行目录>/jump。"""
        if not self.sock:
            return {}, {}, set()
        try:
            out = subprocess.run([self.tmux, "-S", self.sock, "list-panes", "-a", "-F",
                                  PANE_FORMAT,
                                  ";", "list-clients", "-F", "C|#{window_id}|#{client_activity}"],
                                 capture_output=True, text=True, timeout=3).stdout
        except (OSError, subprocess.SubprocessError, UnicodeDecodeError):
            return {}, {}, set()
        rows = [line.split("|") for line in out.splitlines()]
        size = len(Pane._fields)
        panes = [Pane(*x[1:size], "|".join(x[size:])) for x in rows if x[0] == "P" and len(x) > size]
        self.panes = {x.pane: x for x in panes}
        self.heads = {x.pane: printable(x.session_name) for x in panes if x.bar}
        subs = {x.pane: x.sub_mark.lstrip("\u2726") or "\u00b9" for x in panes if x.sub_mark}
        wins = {(x.session, x.window): (x.session_name, int(x.index), x.name) for x in panes}
        count = collections.Counter(sid for sid, _ in wins)
        main = count.most_common(1)[0][0] if count else None
        table, jump = {}, ""
        letters = iter("abcdefghijklm")   # n、o、p 是 tmux 自带的键
        for (sid, wid), (session, index, name) in sorted(wins.items(), key=lambda x: (x[0][0] != main, x[1])):
            if wid in table:   # 几个会话共用的窗口只列一次
                continue
            label = str(index)
            if sid != main:
                letter = next(letters, "")
                label = "M" + letter
                jump += f"{letter} {sid}:{wid}\n" if letter else ""
            table[wid] = Window(label, printable(name), printable(session), index)
        if self.path and self.write and jump != self.jump:
            with open(self.path + ".jump", "w", encoding="utf-8") as f:
                f.write(jump)
            os.replace(self.path + ".jump", os.path.dirname(self.path) + "/jump")
            self.jump = jump
        # 人离开十分钟以上(没按过键),停在眼前的窗口也不算看过
        looking = {x[1] for x in rows if x[0] == "C" and len(x) == 3 and x[2].isdigit() and time.time() - int(x[2]) < 600}
        return table, subs, looking

    def sessions(self):
        """每份读得懂的会话记录:(会话号, 分屏, 状态, 在等什么, 从何时起, 提问过没有, 标题, 目录)。格式不对的跳过,只计数。"""
        self.files = self.parsed = 0
        try:
            names = [x for x in os.listdir(SESSIONS) if re.fullmatch(r"[0-9]+\.json", x)]
        except OSError:
            return
        for name in names:
            try:
                with open(f"/proc/{name[:-5]}/environ", "rb") as f:   # 只取 TMUX 一项:认清是哪个 tmux 服务端
                    env = f.read().split(b"\0")
            except OSError:
                continue   # 进程没了
            if next((x[5:].split(b",")[0].decode(errors="replace") for x in env if x.startswith(b"TMUX=")), "") != self.sock:
                continue
            self.files += 1
            try:
                with open(f"{SESSIONS}/{name}", encoding="utf-8") as f:
                    d = json.load(f)
                if d["kind"] != "interactive":
                    self.parsed += 1
                    continue
                sid, status, why, at = d["sessionId"], d["status"], d.get("waitingFor") or "", d["statusUpdatedAt"] / 1000
                pane = re.search(r":@[0-9]+\.(%[0-9]+)$", d["tmux"]).group(1)
                if not (re.fullmatch(r"[0-9A-Za-z-]{1,64}", sid) and isinstance(status, str) and isinstance(why, str) and 0 < at < 1e11):
                    continue
                row = (sid, pane, status, why, at, bool(d.get("promptedAt")),
                       printable(str(d.get("name") or "")), printable(str(d.get("cwd") or "")))
            except (OSError, ValueError, KeyError, TypeError, AttributeError, OverflowError):
                continue
            self.parsed += 1
            yield row

    def scan(self, now):
        """返回 ({窗口: Window}, [Talk])。Claude 读它自己的记录;Codex 和 AGY 只有状态栏钩子写的在忙 / 停下,给接口用,侧栏不画。"""
        self.ok = False
        table, subs, looking = self.windows()
        talks, alive, changed = [], set(), False
        for sid, pane, status, why, at, asked, title, cwd in self.sessions():
            alive.add(sid)
            row = self.panes.get(pane)   # 用分屏现在所在的窗口;记录里的是启动时的,分屏搬走后就不对了
            if row is None or row.window not in table:
                continue
            wid = row.window
            if wid in looking:
                changed |= self.seen.get(sid, 0) < at
                self.seen[sid] = now
            if status == "waiting":
                state = "approval" if re.search("permission|sandbox|worker", why) else "asking"
            elif status == "busy":
                state = "working"
            elif status == "idle" and pane in subs or status == "shell" and (pane in subs or now - at < SHELL_WAIT):
                state = "background"
            else:
                state = "your_turn" if status in ("idle", "shell") else "unknown"
            seen = not asked or at <= self.seen.get(sid, 0)
            talks.append(Talk("claude", sid, wid, pane, state, at, seen, len(row.subs.split()),
                              subs.get(pane, ""), title, cwd, asked))
        if self.parsed == self.files and set(self.seen) - alive:
            self.seen, changed = {k: v for k, v in self.seen.items() if k in alive}, True
        if changed:
            self.save()
        for pane, row in self.panes.items():
            for agent, status, at in (("codex", row.codex, row.codex_at), ("agy", row.agy, row.agy_at)):
                if status and row.window in table:
                    talks.append(Talk(agent, None, row.window, pane, {"busy": "working", "wait": "your_turn"}.get(status, "unknown"),
                                      float(at) if at.isdigit() else None, None, None, "", "", ""))
        self.ok = bool(table)
        return table, talks

    @staticmethod
    def lines(table, talks, now):
        """侧栏上的 (每个对话一行、按窗口编号排, 每行的去留次序)。只画 Claude;一个窗口里有几个对话就写最要紧的那个。
        去留次序:放不下时号大的先收起。红 ?! 卡住 < 黄 没看过 < 灰 看过 < 蓝 在干活、后台还在跑;同类里等得久的小。
        次序后面带 b 的,侧栏让它的点闪。"""
        best, marks = {}, {}
        for x in talks:
            if x.agent != "claude" or x.state == "unknown" or x.state == "your_turn" and not x.asked:
                continue
            marks[x.window] = marks.get(x.window) or x.mark
            level = {"asking": 0, "approval": 0, "working": 2, "background": 3}.get(x.state, 4 if x.seen else 1)
            if x.state == "your_turn" and now - x.since < 5:
                level = 2   # 刚停下先当还在干活,接着又动起来时点不来回变
            best[x.window] = min(best.get(x.window, (9,)), (level, x.since, "!" if x.state == "approval" else "?" if level == 0 else "\u25cf"))
        order = list(table)
        rank = {wid: i for i, wid in enumerate(sorted(best, key=lambda wid: ((0, 1, 3, 4, 2)[best[wid][0]], best[wid])))}
        out, ranks = [], []
        for wid in sorted(best, key=order.index):
            (level, at, dot), (label, name) = best[wid], table[wid][:2]
            age, mark = ago(int(now - at)).rstrip("前"), marks[wid]
            name = cut(name, W - 4 - width(label) - width(age) - width(mark))
            out.append(ends(c((RED, YELLOW, BLUE, BLUE, DIM)[level], dot) + " " + c(MUTED, label + ":") + c(TEXT, name) + (c(AGY, mark) if mark else ""),
                            c(DIM, age)))
            ranks.append(f"{rank[wid]}{'b' if level == 2 else ''}")
        return out, ranks


# ---------- 给别的程序读的接口 ----------

def report(conf, machine, people, attention, table, talks, now):
    """quota-sidebar status 的内容,字段说明见 sidebar/interface.md。只加字段不改含义;非改不可时 schema 加 1。"""
    def limit_row(x):
        passed = x.reset is not None and x.reset <= now
        left = None if x.reset is None or passed else int(x.reset - now)
        elapsed = None if left is None else max(0, min(100, round((x.span - left) * 100 / x.span)))
        used = None if passed else x.used
        return {"id": x.id, "used_percent": used, "remaining_percent": None if used is None else max(0, 100 - used),
                "resets_at": x.reset, "resets_in_seconds": left, "reset_passed": passed, "window_seconds": x.span,
                "elapsed_percent": elapsed, "ahead_percent": None if used is None or elapsed is None else used - elapsed}

    rows_of = []
    for a in people:
        name, _, plan = a.name.partition(" ")
        rows = [limit_row(x) for x in a.limits]
        rows_of.append({"id": a.id, "name": name, "plan": plan, "updated_at": a.ts,
                       "age_seconds": None if a.ts is None else max(0, int(now - a.ts)),
                       "stale": a.ts is None or now - a.ts > conf["STALE_DIM"], "limits": rows})
    cpu, mem, io, disk, temp = machine.now
    net = []
    for name, past in machine.history.items():
        ms = machine.net.get(name)
        net.append({"name": name, "ok": bool(ms), "ms": ms or None, "success_percent": round(sum(past) * 100 / len(past)),
                    "via": {True: "tailscale_direct", False: "tailscale_relay"}.get(machine.link.get(name))})
    windows = []
    order = {wid: i for i, wid in enumerate(table)}
    for x in sorted(talks, key=lambda x: order[x.window]):
        w = table[x.window]
        windows.append({"agent": x.agent, "state": x.state, "needs_you": x.state in ("asking", "approval") or x.state == "your_turn" and x.asked,
                        "blocked": x.state in ("asking", "approval"), "seen": x.seen, "asked": x.asked,
                        "since": None if x.since is None else int(x.since),
                        "seconds": None if x.since is None else max(0, int(now - x.since)), "subagents": x.subagents,
                        "label": w.label, "tmux_session": w.session, "window_index": w.index, "window_name": w.name,
                        "window_id": x.window, "pane_id": x.pane, "session_id": x.id, "title": x.title, "cwd": x.cwd})
    return {"schema": 1, "generated_at": now, "accounts": rows_of, "windows": windows if attention.ok else None,
            "claude_sessions": {"files": attention.files, "parsed": attention.parsed} if attention.ok else None,
            "host": {"cpu_percent": cpu, "memory_percent": mem, "io_wait_percent": io, "disk_percent": disk, "temperature_c": temp}, "network": net}


# ---------- 画面 ----------

def set_timezone(conf):
    if os.environ.get("TZ") != conf["TIMEZONE"]:
        os.environ["TZ"] = conf["TIMEZONE"]
        time.tzset()


def pad(line):
    return line + " " * max(0, W - width(line))


def write_file(path, text):
    with open(f"{path}.tmp", "w", encoding="utf-8") as f:
        f.write(text)
    os.replace(f"{path}.tmp", path)


def uptime():
    """开机多久,如 15H / 3D / 1M,与底部左下角同一个脚本。"""
    script = os.path.join(os.path.dirname(os.path.realpath(__file__)), "../claude/tmux-uptime.sh")
    try:
        return printable(subprocess.run(["bash", script], capture_output=True, text=True, timeout=3).stdout)[:4]
    except (OSError, subprocess.SubprocessError, UnicodeDecodeError):
        return ""


def head_line(name, up):
    """嵌在上边框里的标题:会话名带底色,右边是开机多久,中间接着画边框。"""
    right = c(MUTED, f" {up} ") if up else ""
    name = cut(name, W - 2 - width(right))
    left = f"\033[1;48;2;69;71;90m{c(TEXT, f' {name} ')}" if name else ""
    return left + c(LINE, "─" * (W - width(left) - width(right))) + right


def foot_line(now):
    """嵌在下边框右边的时间,和左上角会话名同样的底色。"""
    return c(LINE, "─" * (W - 8)) + "\033[1;48;2;69;71;90m" + c(TEXT, time.strftime(" %H:%M ", time.localtime(now))) + c(LINE, "─")


def frame_text(now, heads, machine, blocks, todo, ranks):
    """第一行:时刻、内容的校验和(没变侧栏就不用重画)、开头几行、机器几行、对话几行、每个账号「全部行数/去掉标尺后行数」;
    第二行:分隔线;然后四段依次排。开头每行是「分屏号 那条侧栏的第一行」,各侧栏只取自己那行,「clock」那行是下边框里的时间,都要;对话每行是「去留次序 内容」。怎么拼、放不下时去掉什么由侧栏自己定(quota-sidebar.sh 的 fit)。"""
    heads = [f"{pane} {pad(line)}" for pane, line in sorted({**heads, "clock": foot_line(now)}.items())]
    todo = [f"{rank} {pad(line)}" for rank, line in zip(ranks, todo)]
    sizes = [len(heads), len(machine), len(todo)] + [f"{len(b)}/{len(b) - b.tracks}" for b in blocks]
    sizes = " ".join(str(x) for x in sizes)
    body = "".join(pad(x) + "\n" for x in [c(LINE, "─" * W), *heads, *machine, *sum(blocks, []), *todo])
    return f"{now} {zlib.crc32((sizes + body).encode())} {sizes}\n{body}"


def safe_scan(attention, now):
    """对话这块依赖没有承诺的格式,出什么错都只丢这一块,不连累额度和机器状态。"""
    try:
        return attention.scan(now)
    except Exception:   # pylint: disable=broad-except
        traceback.print_exc()
        attention.parsed, attention.ok = 0, False
        return {}, []


def once(folder):
    """打印一次就退出。带运行目录 = 给接口用的 JSON(没有侧栏开着时),只读那里记的「看过没有」。"""
    machine = Machine()
    time.sleep(0.2)
    machine.read()
    now, conf = int(os.environ.get("TMUX_CLAUDE_NOW") or time.time()), load_conf()
    set_timezone(conf)
    attention = Attention(folder, write=False)
    table, talks = safe_scan(attention, now)
    people = accounts(conf, now)
    if folder:
        print(json.dumps(report(conf, machine, people, attention, table, talks, now), ensure_ascii=False))
        return
    todo, _ = Attention.lines(table, talks, now)
    sep = [c(LINE, "─" * W)]
    quota = sum(([""] + b for b in quota_blocks(conf, people, now)), [])[1:]
    print("\n".join(pad(x) for x in machine.lines(conf) + sep + quota + (sep + todo if todo else [])))


def main():
    os.umask(0o077)   # 窗口名、对话标题只给自己看
    if sys.argv[1] in ("--once", "--json"):
        once(sys.argv[2] if sys.argv[1] == "--json" else None)
        return
    folder = sys.argv[1]
    lock = open(f"{folder}/collect.lock", "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        return   # 已经有一份在跑
    readers = open(f"{folder}/readers", "a")
    machine, attention = Machine(), Attention(folder)
    time.sleep(0.3)
    shown = False
    up, up_at = "", None
    while True:
        conf = load_conf()
        if up_at is None or time.monotonic() - up_at > 300:
            up, up_at = uptime(), time.monotonic()
        set_timezone(conf)
        machine.tick_net(ping_hosts(conf))
        machine.read()
        for _ in range(TICK // 2):   # 机器状态 6 秒一次;对话状态 2 秒一次,这样扫一眼就切走也算看过
            now = int(time.time())
            table, talks = safe_scan(attention, now)
            people = accounts(conf, now)
            heads = {pane: head_line(name, up) for pane, name in attention.heads.items()}
            write_file(f"{folder}/frame", frame_text(now, heads, machine.lines(conf), quota_blocks(conf, people, now), *attention.lines(table, talks, now)))
            write_file(f"{folder}/status.json", json.dumps(report(conf, machine, people, attention, table, talks, now), ensure_ascii=False) + "\n")
            time.sleep(2)
            if not shown and machine.net_thread and not machine.net_thread.is_alive():
                shown = True   # 第一次测完马上显示,不等下一轮
                break
        try:
            fcntl.flock(readers, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return   # 没有侧栏开着了
        except OSError:
            pass


if __name__ == "__main__":
    main()
