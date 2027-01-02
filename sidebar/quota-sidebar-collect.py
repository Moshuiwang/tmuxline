#!/usr/bin/env python3
"""额度侧栏的后台:全机只跑一份,每 2 秒把整幅画面写成文件,各窗口的侧栏照着显示。

- 额度只读状态栏已有的缓存,不查接口。
- 要你管的对话读 Claude 自己记的会话状态,不加钩子、不耗额度,不读对话内容。
- 待定单(trace-kit 的 asks.json)只读,条数写成角标;做法在 sidebar_asks.py。
- 延迟每分钟测一次:ping 本机配置里写的两台机器(北京、另一台),对 Cloudflare 一问一答。
- 底部两行时的圆点和时长也由它算,写进分屏变量(2026-12-26 起,代替原来每秒跑一次的 tmux-claude-age.sh);窗口名跟着对话名走。
- 侧栏全关(侧栏运行时对 readers 文件持共享锁,拿得到独占锁就说明没人看了)、也没有人连着 tmux 时自己退出;
  有侧栏但没人连着时放慢。退出后由状态栏的 quota-sidebar line 或侧栏自己再拉起来。
用法:quota-sidebar-collect.py <运行目录>    常驻
     quota-sidebar-collect.py --once       打印一幅就退出(测试用,不测延迟)
     quota-sidebar-collect.py --marks      只把圆点、时长、窗口名写一遍就退出(测试用)
     quota-sidebar-collect.py --json <运行目录>  打印一次接口内容就退出(没有侧栏开着时由 quota-sidebar status 调用)
测试用环境变量:TMUX_CLAUDE_DIR、TMUX_CODEX_STATE_DIR、TMUX_AGY_STATE_DIR、TMUX_CLAUDE_NOW(与状态栏脚本同名同义)。
"""

import collections
import fcntl
import glob
import http.client
import os
import json
import re
import signal
import socket
import subprocess
import sys
import threading
import time
import traceback
import unicodedata
import zlib

sys.dont_write_bytecode = True   # 运行目录就是仓库,不往里写缓存
sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import sidebar_asks   # noqa: E402

HOME = os.path.expanduser("~")
CLAUDE_DIR = os.environ.get("TMUX_CLAUDE_DIR") or f"{HOME}/.claude"
CODEX_DIR = os.environ.get("TMUX_CODEX_STATE_DIR") or f"{HOME}/.local/state/tmux-codex-quota"
AGY_DIR = os.environ.get("TMUX_AGY_STATE_DIR") or f"{HOME}/.local/state/tmux-agy-quota"
CONF = f"{CLAUDE_DIR}/tmuxline.conf"
SESSIONS = os.environ.get("QUOTA_SIDEBAR_SESSIONS") or f"{HOME}/.claude/sessions"

W = 14   # 边框里面的宽度,quota-sidebar.sh 的 W 是连边框的 16;14 = 7 天每天两个点
TICK, NET_EVERY = 6, 60
IDLE_TICK = 8   # 没人连着 tmux 时多久一次;侧栏超过 20 秒没新画面会另起后台,要留足余量
HOUR, DAY = 3600, 86400
RESET = "\033[0m"
ASK, DUE, SUGGEST = "#f38ba8", "#e4b35e", "#a6c98b"   # 待定的角标、到点默认、建议
TEXT, MUTED, DIM, LINE = "#cdd6f4", "#7f849c", "#6c7086", "#585b70"   # LINE 与 quota-sidebar.sh 的边框同色
DOT = "#585b70"
GREEN, YELLOW, RED = "#a6c98b", "#e4b35e", "#df8896"
TEAL = "#94e2d5"   # 后台命令个数:名字可能是蓝的,用另一种颜色分开
FAINT = "#45597d"   # 没有空心图标的编号,闪的时候换成这个暗蓝
BLUE = "#89b4fa"   # 在干活的点,与 quota-sidebar.sh 里闪的那个同色
CLAUDE, CODEX, AGY = "#fab387", "#89b4fa", "#cba6f7"   # AGY 用紫色,与底部一致;绿色只留给「正常」

SIGNAL = "\U000f08bf\U000f08bc\U000f08bd\U000f08be"   # 信号塔:空、1 格、2 格、3 格
WORLD = {"CF": ("www.cloudflare.com", "/cdn-cgi/trace")}

DEFAULTS = {
    "TIMEZONE": "UTC", "USED_YELLOW": 50, "USED_RED": 80, "STALE_DIM": 1800,
    "SIDEBAR_CLAUDE": "Claude", "SIDEBAR_CODEX": "Codex", "SIDEBAR_CODEX2": "Codex 2", "SIDEBAR_AGY": "AGY",
    "SIDEBAR_PING": "", "SIDEBAR_PING2": "", "SIDEBAR_DISK2": "",
    "SIDEBAR_TK_ASK": "", "SIDEBAR_CLAUDE_BIN": "",   # 浮窗用的两个命令在哪;空 = 按 PATH 找
    "SIDEBAR_ASK_STYLE": "cell",   # 待定角标画在哪:cell = 编号后面那一格;name = 编号整个变红,数字放到名字后面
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
                elif value or key.startswith(("SIDEBAR_PING", "SIDEBAR_DISK")):
                    long = 300 if key in ("SIDEBAR_TK_ASK", "SIDEBAR_CLAUDE_BIN") else 40
                    conf[key] = "".join(ch for ch in value if ch.isprintable())[:long]
    except (OSError, UnicodeDecodeError):
        pass
    for key in ("SIDEBAR_PING", "SIDEBAR_PING2"):
        if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9.:-]*", conf[key]):
            conf[key] = ""
    if not conf["SIDEBAR_DISK2"].startswith("/"):
        conf["SIDEBAR_DISK2"] = ""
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
    while text and width(text) > room:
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


# 一条限额:id 给接口用;used 已用%;reset 重置时刻;span 窗口长度;number 单独写一行数字;show 侧栏上画不画;mark 标尺上「现在」那条竖线用什么字。
# 账号有几条限额就给几条,加一种限额只要在 accounts 里多给一条。
Limit = collections.namedtuple("Limit", "id used reset span number show fresh mark", defaults=[False, "\u2223"])   # fresh = 还没开始计时
Account = collections.namedtuple("Account", "id name color ts limits")   # ts 为 None 表示没数据


def limit(id_, used, reset, ts, now, span, number=True, show=True, mark="\u2223"):
    # 没用过的额度没有真的在倒计时:接口每次都答「查询那一刻 + 整个周期」
    if used == 0 and reset is not None and ts and abs(reset - ts - span) <= 120:
        return Limit(id_, used, None, span, number, show, True, mark)
    if reset is not None and reset - now > 8 * DAY:   # 离谱的时刻当作缺失
        reset = None
    return Limit(id_, used, reset, span, number, show, False, mark)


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
        limit("5h", *r[1:3], r[0], now, 5 * HOUR), limit("7d", *r[3:5], r[0], now, 7 * DAY),
        limit("7d_fable", *r[5:7], r[0], now, 7 * DAY, number=False, mark="f")])

    for id_, name, folder, home in (("codex", conf["SIDEBAR_CODEX"], CODEX_DIR, ".codex"),
                                    ("codex2", conf["SIDEBAR_CODEX2"], CODEX_DIR + "-2", ".codex-2")):
        row = read_row(f"{folder}/tmux-codex-usage.dat", 7)
        if row is None and not os.path.exists(f"{HOME}/{home}/auth.json"):
            continue   # 这台机器没登录这个账号
        r = row or [0] + [None] * 6
        h5 = r[1:3]
        if h5[0] is not None and h5 == r[3:5]:   # 老数据把 7 天误写成 5 小时,与状态栏同样处理
            h5 = [None, None]
        add(id_, name, CODEX, row, [limit("5h", *h5, r[0], now, 5 * HOUR), limit("7d", *r[3:5], r[0], now, 7 * DAY)])

    row = read_row(f"{AGY_DIR}/tmux-agy-usage.dat", 15)
    if row or os.path.exists(AGY_DIR):
        r = row or [0] + [None] * 14
        # 侧栏只画主额度:Gm;还单独给 Ar 的老账号,两个里取用得多的。3p(Claude 和 GPT)是另算的,侧栏不画,接口照给
        weeks = [("7d_3p", r[3], r[4]), ("7d_ar", r[5], r[6]), ("7d_gm", r[7], r[8])]
        main = max((w for w in weeks[1:] if w[1] is not None), key=lambda w: ((w[2] or 0) > now, w[1]), default=None)
        add("agy", conf["SIDEBAR_AGY"], AGY, row, [limit("5h", *r[1:3], r[0], now, 5 * HOUR)] + [
            limit(*w, r[0], now, 7 * DAY, show=w is main) for w in weeks])
    return out


def left_text(reset, now):
    """离重置还有多久,最多两个单位:3d12h、1h25m、25m。"""
    minutes = max(1, (reset - now + 30) // 60)
    hours, minutes = divmod(minutes, 60)
    if hours >= 24:
        return f"{hours // 24}d{hours % 24}h"
    return f"{hours}h{minutes}m" if hours else f"{minutes}m"


def reset_text(reset):
    """重置的具体时刻,按配置的 TIMEZONE,如 12-27 02:00 UTC+8。接口给的时刻会差一两秒,四舍五入到整分。"""
    at = time.localtime((reset + 30) // 60 * 60)
    return f"{time.strftime('%m-%d %H:%M', at)} {zone_text(at.tm_gmtoff)}"


def track(x, now, color, stale):
    """标尺,铺满一行:粗点 = 已用,细点 = 没用,短竖线 = 现在。顺序固定 5 小时、7 天、Fable,不写名字;Fable 的竖线写成 f。
    周限额一天两个点,竖线右边有几个就还剩几个半天。
    竖线正好落在最后一个粗点上 = 用得和时间一样快,竖线用粗点的颜色。"""
    if x.reset is not None and x.reset <= now:
        return c(DOT, "\u00b7" * W)
    here = None if x.reset is None else max(0, min(W - 1, (x.span - x.reset + now) * W // x.span))
    cells = [c(DIM if stale else color, "\u2022") if (i + 0.5) * 100 / W <= x.used else c(DOT, "\u00b7") for i in range(W)]
    full = sum((i + 0.5) * 100 / W <= x.used for i in range(W))
    if here is not None:
        cells[here] = c(MUTED if stale else color if here == full - 1 else TEXT, x.mark)
    return "".join(cells)


def used_text(used, color, stale, conf):
    shown = DIM if stale else level(used, conf["USED_YELLOW"], conf["USED_RED"])
    return c(DIM if stale else color, pie(used)) + c(shown, percent(used))


def quota_line(x, now, color, stale, conf):
    if x.reset is not None and x.reset <= now:
        return ends(c(DIM, "\U000f0130  --"), c(DIM, "已重置"))
    if x.reset is None:
        when = "-" if x.fresh else "--"   # - 还没开始计时;-- 不知道
    else:
        when = left_text(x.reset, now)
    return ends(used_text(x.used, color, stale, conf), c(DIM if stale else MUTED, when))


def quota_flat(numbers, now, color, stale, conf):
    """精简到底时各条额度排成一行,只有饼图和百分比:5 小时在左,周额度在右。"""
    cells = {}
    for x in numbers:
        passed = x.reset is not None and x.reset <= now
        cells.setdefault(x.span > DAY, c(DIM, "\U000f0130  --") if passed else used_text(x.used, color, stale, conf))
    return ends(cells.get(False, ""), cells.get(True, ""))


class Block(list):
    """一个账号的几行。plain = 去掉标尺后剩几行;flat = 再精简时标题下面换成这几行。"""

    def __init__(self, lines, plain=None, flat=()):
        super().__init__(lines)
        self.plain, self.flat = len(lines) if plain is None else plain, list(flat)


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
        numbers = [x for x in limits if x.number]
        blocks.append(Block([title] + [quota_line(x, now, color, stale, conf) for x in numbers] + [track(x, now, color, stale) for x in limits],
                            1 + len(numbers), [quota_flat(numbers, now, color, stale, conf)] if numbers else []))
    return blocks


# ---------- 机器和网络 ----------

class Machine:
    def __init__(self):
        self.cpu_prev = self.cpu_now()
        self.io_prev = self.io_now()
        self.now = 0, 0, None, 0, None   # 处理器%、内存%、等硬盘%、硬盘空间%、温度
        self.second = None      # 第二块硬盘 (忙的时间%, 空间%);None = 没配置
        self.second_prev = None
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
    def disk(path="/"):
        s = os.statvfs(path)
        used = s.f_blocks - s.f_bfree
        return round(used * 100 / (used + s.f_bavail))   # 与 df 相同

    def second_disk(self, path):
        """第二块硬盘 (忙的时间%, 空间%),没挂上或读不到写 None。
        等硬盘的时间内核只按整机记,分不出是哪块盘;这里用这块盘有读写没做完的时间占比,意思最接近。"""
        prev, self.second_prev = self.second_prev, None
        try:
            dev = os.stat(path).st_dev
            if dev == os.stat("/").st_dev:   # 没挂上时这个目录落在系统盘,别拿系统盘的数冒充
                return None, None
            with open(f"/sys/dev/block/{os.major(dev)}:{os.minor(dev)}/stat") as f:
                busy = int(f.read().split()[9])   # 毫秒
            used = self.disk(path)
        except (OSError, ValueError, IndexError, ZeroDivisionError):
            return None, None
        self.second_prev = dev, time.monotonic(), busy
        if not prev or prev[0] != dev or self.second_prev[1] <= prev[1]:
            return None, used
        return max(0, min(100, round((busy - prev[2]) / (self.second_prev[1] - prev[1]) / 10))), used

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

    def read(self, second=""):
        self.now = self.cpu(), self.memory(), self.io_wait(), self.disk(), self.temperature()
        self.second = self.second_disk(second) if second else None

    def lines(self, conf):
        cpu, mem, io, disk, temp = self.now

        def disk_cell(busy, used):   # 硬盘:数字是等硬盘(第二块是忙)的时间,空间快满只让图标变色
            return c(level(used or 0, 80, 90, MUTED), "\U000f02ca") + c(level(busy or 0, 20, 50, TEXT), "  --" if busy is None else percent(busy))

        if self.second:
            right = disk_cell(*self.second)
        else:   # 只有一块盘的机器:这一格显示温度
            right = c("#fab387", "\U000f050f") + c(level(temp or 0, 75, 85, TEXT), "  --" if temp is None else percent(temp).replace("%", "°"))
        out = [
            # 字体里名叫 memory 的图标画的是处理器,名叫 chip 的像内存条,按画出来的样子用
            ends(c("#89b4fa", "\U000f035b") + c(level(cpu, 80, 90, TEXT), percent(cpu)),
                 c("#cba6f7", "\U000f061a") + c(level(mem, 80, 90, TEXT), percent(mem))),
            ends(disk_cell(io, disk), right),
        ]
        out += [self.net_line(name, 600, 1000) for name in ping_hosts(conf)]
        out += [self.net_line(name, 200, 800) for name in WORLD]
        return out


# ---------- 要你管的对话 ----------

def badge(label):
    """窗口编号的圆圈图标 (实心, 空心):0–9 和别的会话的 Ma…Mm。两位数没有这种图标,直接写数字。"""
    if re.fullmatch("[0-9]", label):
        at = 0xF0C9E + 2 * int(label)
    elif re.fullmatch("M[a-m]", label):
        at = 0xF0BEC + 3 * (ord(label[1]) - ord("a"))
    else:
        return label, label
    return chr(at), chr(at + 1)


Pane = collections.namedtuple("Pane", "window session index pane pid sub_mark subs claude claude_at claude_age codex codex_at codex_age codex_id "
                              "agy agy_at agy_age auto named_at bar session_name name")
PANE_FORMAT = "P|" + "|".join(("#{window_id}", "#{session_id}", "#{window_index}", "#{pane_id}", "#{pane_pid}", "#{@claude_sub_mark}", "#{@claude_subs}",
                               "#{@claude_state}", "#{@claude_since}", "#{@claude_age}", "#{@codex_state}", "#{@codex_since}", "#{@codex_age}", "#{@codex_id}",
                               "#{@agy_state}", "#{@agy_since}", "#{@agy_age}", "#{@auto_name}", "#{@name_at}", "#{@quota_sidebar_pane}",
                               "#{s/[|]/ /:session_name}", "#{window_name}"))   # 与 Pane 逐项对应;名字放最后,里面可以有 |
Window = collections.namedtuple("Window", "label name session index")
# state:working 在干活 / background 说完了、后台命令或子代理还在跑 / asking 在问你 / approval 等你批准 / your_turn 说完了轮到你 / unknown
Talk = collections.namedtuple("Talk", "agent id window pane state since seen subagents mark title cwd asked renamed shells", defaults=[True, None, 0])   # asked=False:刚打开,还没提过问;renamed:标题是人用 /rename 起的,什么时候;自动起的为 None;shells:有几条后台命令在跑
SHELL_WAIT = 600   # 后台命令自己跑满这么久还没停就算常驻的(监听之类一直不会停),不再等它,当作轮到你
UPTIME = time.time() - time.clock_gettime(time.CLOCK_BOOTTIME)   # 开机时刻


SHELL_LONG = 120   # 在干活时,跑满这么久的命令才算后台的:前台命令默认最多等 2 分钟,到点自动转后台


def shells(pid):
    """这个 Claude 还在跑的后台命令各是什么时候启动的。在干活时前台命令长得一样,由调用处按跑了多久来分。
    认法:它的子进程里,输出写进 …/tasks/<编号>.output 的。认不出(Claude 改了写法)就是空的。"""
    out = []
    for task in glob.glob(f"/proc/{pid}/task/*/children"):
        try:
            with open(task, encoding="ascii") as f:
                kids = f.read().split()
        except OSError:
            continue
        for kid in kids:
            try:
                if re.search(r"/tasks/[^/]+\.output$", os.readlink(f"/proc/{kid}/fd/1")):
                    with open(f"/proc/{kid}/stat", encoding="utf-8", errors="replace") as f:
                        out.append(UPTIME + int(f.read().rpartition(")")[2].split()[19]) / os.sysconf("SC_CLK_TCK"))
            except (OSError, ValueError, IndexError):
                continue
    return out


class Attention:
    """读 Claude 自己记的会话状态(~/.claude/sessions/<进程号>.json,官方没写明格式,字段不对就当没有),
    分成:在干活(蓝点闪)、说完了但后台还在跑(蓝点不闪)、在问你、等你批准、说完了轮到你(没看过黄点,看过灰点)。看没看过按 tmux 里有没有切到那个窗口算,记在 <运行目录>/seen.json。"""

    def __init__(self, folder, write=True):
        self.path = f"{folder}/seen.json" if folder else None
        self.write, self.jump, self.panes = write, None, {}
        self.clients = 0   # 有几个人连着 tmux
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
        if len(sock) > 1:   # 用服务端自己的 tmux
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
        self.clients = 0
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
        self.clients = sum(x[0] == "C" for x in rows)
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
        """每份读得懂的会话记录:(会话号, 分屏, 状态, 在等什么, 从何时起, 提问过没有, 标题, 目录, 人改标题的时刻, 进程号)。格式不对的跳过,只计数。"""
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
                       printable(str(d.get("name") or "")), printable(str(d.get("cwd") or "")),
                       float(d.get("nameSince") or 0) / 1000 if d.get("nameSource") == "user" else None, int(name[:-5]))
            except (OSError, ValueError, KeyError, TypeError, AttributeError, OverflowError):
                continue
            self.parsed += 1
            yield row

    def scan(self, now):
        """返回 ({窗口: Window}, [Talk])。Claude 读它自己的记录;Codex 和 AGY 只有状态栏钩子写的在忙 / 停下,给接口用,侧栏不画。"""
        self.ok = False
        table, subs, looking = self.windows()
        talks, alive, changed = [], set(), False
        for sid, pane, status, why, at, asked, title, cwd, renamed, pid in self.sessions():
            alive.add(sid)
            row = self.panes.get(pane)   # 用分屏现在所在的窗口;记录里的是启动时的,分屏搬走后就不对了
            if row is None or row.window not in table:
                continue
            wid = row.window
            if wid in looking:
                changed |= self.seen.get(sid, 0) < at
                self.seen[sid] = now
            back = shells(pid) if status in ("shell", "busy", "waiting") else []
            if status != "shell":
                back = [x for x in back if now - x >= SHELL_LONG]
            if status == "waiting":
                state = "approval" if re.search("permission|sandbox|worker", why) else "asking"
            elif status == "busy":
                state = "working"
            elif status == "idle" and pane in subs or status == "shell" and (pane in subs or now - max(back, default=at) < SHELL_WAIT):
                state = "background"
            else:
                state = "your_turn" if status in ("idle", "shell") else "unknown"
            seen = not asked or at <= self.seen.get(sid, 0)
            talks.append(Talk("claude", sid, wid, pane, state, at, seen, len(row.subs.split()),
                              subs.get(pane, ""), title, cwd, asked, renamed, len(back)))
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
    def lines(table, talks, now, asks=None, note=None, style="cell"):
        """侧栏上的对话,给两种画法:(每个对话一行, 精简成编号的几行),都按窗口编号排。只画 Claude;一个窗口里有几个对话就写最要紧的那个。
        每行是 (哪几格要闪, 内容)。编号和名字一起上色,在干活的只闪编号:红 卡住(在问你、等批准),黄 没看过,灰 看过,蓝 在干活、后台还在跑。
        要闪的写成 列:亮时:暗时,几处用逗号隔开,没有就是 -;列从边框算起,第一格是 2。
        asks = 各窗口的待定角标 {窗口: (字, 只有没说清的, 从何时)},占编号后面那一格空位;有角标的窗口一定列出来。
        note = 待定单读不出时的一句话,红色写在最后。
        style = name 时不占那一格:有明确要定的,编号整个红,数字跟在名字后面(只有没说清的,编号不变色,名字后面灰 ?);只剩编号时只有红色。"""
        best, marks, backs = {}, {}, {}
        for x in talks:
            if x.agent != "claude" or x.state == "unknown" or x.state == "your_turn" and not x.asked:
                continue
            marks[x.window] = marks.get(x.window) or x.mark
            backs[x.window] = backs.get(x.window, 0) + x.shells
            level = {"asking": 0, "approval": 0, "working": 2, "background": 3}.get(x.state, 4 if x.seen else 1)
            if x.state == "your_turn" and now - x.since < 5:
                level = 2   # 刚停下先当还在干活,接着又动起来时点不来回变
            best[x.window] = min(best.get(x.window, (9,)), (level, x.since))
        asks = asks or {}
        for wid, (_, _, since) in asks.items():   # 没有 Claude 对话可画(比如 Codex 的窗口):灰着列出来,角标有处可挂
            best.setdefault(wid, (4, since))
        order = list(table)
        shown = sorted(best, key=order.index)
        col = max((width(badge(table[wid].label)[0]) for wid in shown), default=0)   # 编号这一列多宽:有两位数时名字也对齐
        out, cells = [], []
        for wid in shown:
            (level, at), (label, name) = best[wid], table[wid][:2]
            color, loud = (RED, YELLOW, BLUE, BLUE, DIM)[level], bold if level < 2 else str   # 要人管的加粗
            age, mark = ago(int(now - at)).rstrip("前"), marks.get(wid, "")
            ask = c(MUTED if asks[wid][1] else ASK, asks[wid][0]) if wid in asks else ""
            tail, number = "", color   # name 写法:数字挪到名字后面,编号自己变红
            if style == "name" and ask:
                tail, ask, number = ask, "", color if asks[wid][1] else ASK
            back = "" if not backs.get(wid) else chr(0x2080 + backs[wid]) if backs[wid] < 10 else "\u2089\u208a"   # 右下角:几条后台命令
            room = W - col - 2 - width(age) - width(mark) - width(tail)
            if room - width(back) < 1:   # 实在没地方:先舍右下角的
                back = ""
            name = cut(name, room - width(back))
            on, off = badge(label)
            small_on, small_off = c(number, on), c(number if on != off else FAINT, off)
            line = ends(loud(small_on) + ask + " " * (col - width(on) + 1 - width(ask)) + loud(c(color, name)) + tail + (c(AGY, mark) if mark else "") + (c(TEAL, back) if back else ""), c(DIM, age))
            out.append((f"2:{small_on}:{small_off}" if level == 2 else "-", line))
            cells.append((width(on), small_on, small_off if level == 2 else None, ask))
        small, used = [], W
        for size, on, off, ask in cells:
            if used + size + width(ask) > W:
                small.append(([], []))
                used = 0
            blink, texts = small[-1]
            if off:
                blink.append(f"{used + 2}:{on}:{off}")
            texts.append((on, ask))
            used += size + 1   # 隔一格:图标后面有空格,终端才会画大;有角标的,这一格给角标
        small = [(",".join(blink) or "-", "".join(on + (ask or " ") for on, ask in texts[:-1]) + "".join(texts[-1])) for blink, texts in small]
        if note:
            out.append(("-", c(ASK, note)))
            small.append(("-", c(ASK, note)))
        return out, small


def pending(attention, table, talks):
    """(全部待定, 出错说明, 各窗口角标, 标题旁的角标文字)。待定单坏了也不能连累别的,出错只丢这一块。"""
    try:
        items, error = sidebar_asks.load()
        entries = sidebar_asks.collect(items, talks, table, attention.panes)
        windows, rest = sidebar_asks.badges(entries)
    except Exception:   # pylint: disable=broad-except
        complain()
        entries, error, windows, rest = [], "待定单读不出", {}, None
    title = c(ASK, "!") if error else c(MUTED if rest[1] else ASK, rest[0]) if rest else ""
    return entries, error, windows, title


# ---------- 底部的圆点和时长、窗口名 ----------

AGENTS = ("claude", "codex", "agy")
WAIT_WARN = 600   # 等你超过这么久,底部的时长变黄
SUB_STALE = 1800   # 与 tmux-claude-hook.sh 一致
TREE_EVERY = 10   # 查进程树要读全机进程,隔久一点
SHELL_NAMES = {"", "bash", "zsh", "sh", "fish", "dash", "tmux", "node", *AGENTS}   # 没人起过名字的窗口,tmux 按程序名叫它
NAME_AUTO, NAME_MAX = 16, 40   # 自动起的名字最多几格(8 个汉字);人起的最多几格
CODEX_INDEX = os.environ.get("QUOTA_SIDEBAR_CODEX_INDEX") or f"{HOME}/.codex/session_index.jsonl:{HOME}/.codex-2/session_index.jsonl"


def agent_panes():
    """{(进程号, 哪家)}:这个进程自己或它下面有哪家的程序在跑。"""
    parent, found = {}, []
    for pid in filter(str.isdigit, os.listdir("/proc")):
        try:
            with open(f"/proc/{pid}/stat", encoding="utf-8", errors="replace") as f:
                head, _, rest = f.read().rpartition(")")
        except OSError:
            continue
        parent[pid] = rest.split()[1]
        name = head.partition("(")[2]
        found += [(pid, agent) for agent in AGENTS if name.startswith(agent)]
    live = set()
    for pid, agent in found:
        while pid in parent and (pid, agent) not in live:
            live.add((pid, agent))
            pid = parent[pid]
    return live


def window_title(text, room):
    """对话名当窗口名用:去掉 tmux 会另作解释的字符(# 样式、; 分隔命令、| 本程序的分隔符),太长截短。"""
    text = " ".join(re.sub("[#;|]", " ", printable(text)).split())
    return text if width(text) <= room else cut(text, room - 1).rstrip() + "…"


class Marks:
    """底部两行时第 2 行的圆点和时长:钩子只在事件发生时写一次状态,漏报就一直错着,这里按 Claude 自己的记录校正;
    程序没了(被杀、崩溃时退出钩子不触发)就清掉。窗口名跟着对话名走,人改过的以最后一次改的为准。
    只写变了的:tmux 每次 set-option 都会整屏重画。"""

    def __init__(self, attention):
        self.att, self.live, self.live_at = attention, None, None
        self.codex_names, self.codex_read = {}, {}

    def update(self, table, talks, now):
        if not self.att.ok:
            return
        cmds = self.names(table, talks, now) + self.dots(talks, now)
        if cmds:
            args = [x for cmd in cmds for x in (*cmd, ";")][:-1]
            subprocess.run([self.att.tmux, "-S", self.att.sock, *args], capture_output=True, timeout=5, check=False)

    def dots(self, talks, now):
        recorded = {}   # 分屏 → 这个分屏里最近有动静的 Claude 对话
        for x in talks:
            if x.agent == "claude" and (x.pane not in recorded or x.since > recorded[x.pane].since):
                recorded[x.pane] = x
        rows = self.att.panes.values()
        # 要不要查进程树:有状态、又没有活着的会话记录能证明的。分屏列表是先拿的,状态由活着的进程写,后查一定能看到它
        if any((x.claude or x.subs) and x.pane not in recorded or x.codex or x.agy for x in rows):
            if self.live_at is None or time.monotonic() - self.live_at >= TREE_EVERY:
                self.live, self.live_at = agent_panes(), time.monotonic()
                fresh = True
            else:
                fresh = False
        else:
            fresh, self.live_at = False, None
        out = []
        for x in rows:
            def put(**values):
                for key, value in values.items():
                    out.append(("set-option", "-p", "-t", x.pane, f"@{key}", value) if value else ("set-option", "-pu", "-t", x.pane, f"@{key}"))

            claude, claude_at, codex, agy = x.claude, x.claude_at, x.codex, x.agy
            talk = recorded.get(x.pane)
            if talk:
                state = {"working": "busy", "asking": "stuck", "approval": "stuck", "background": "back", "your_turn": "wait"}.get(talk.state)
                if state and (claude or talk.asked):   # 刚打开、还没提过问:不画点
                    if (claude, claude_at) != (state, str(int(talk.since))):
                        claude, claude_at = state, str(int(talk.since))
                        put(claude_state=claude, claude_since=claude_at)
            elif fresh and (claude or x.subs) and (x.pid, "claude") not in self.live:
                claude = ""
                put(claude_state="", claude_subs="", claude_sub_mark="")
            if any(not e.rpartition(":")[2].isdigit() or now - int(e.rpartition(":")[2]) >= SUB_STALE for e in x.subs.split()) and (talk or claude):
                self.prune(x.pane, now)
            if fresh and codex and (x.pid, "codex") not in self.live:
                codex = ""
                put(codex_state="", codex_pending="", codex_busy="", codex_id="")
            if fresh and agy and (x.pid, "agy") not in self.live:
                agy = ""
                put(agy_state="")
            for agent, state, at, age in (("claude", claude, claude_at, x.claude_age), ("codex", codex, x.codex_at, x.codex_age), ("agy", agy, x.agy_at, x.agy_age)):
                if not state:
                    if at or age:
                        put(**{f"{agent}_since": "", f"{agent}_age": ""})
                    continue
                if not at.isdigit():
                    at = str(now)
                    put(**{f"{agent}_since": at})
                text = self.age(state, now - int(at))
                if text != age:
                    put(**{f"{agent}_age": text})
        return out

    @staticmethod
    def age(state, seconds):
        seconds = max(0, seconds)
        text = f"{seconds // 60}m" if seconds < 3600 else f"{seconds // 3600}h"
        return f"#[fg=#f9e2af]{text}" if state in ("wait", "stuck") and seconds >= WAIT_WARN else text

    def prune(self, pane, now):
        """子代理被强杀时不报结束:过期的交给钩子脚本清(它有锁,不会和正在写的钩子打架)。"""
        hook = os.path.join(os.path.dirname(os.path.realpath(__file__)), "../claude/tmux-claude-hook.sh")
        env = {**os.environ, "TMUX_CLAUDE_TMUX": f"{self.att.tmux} -S {self.att.sock}", "TMUX_CLAUDE_NOW": str(now)}
        subprocess.run(["bash", hook, "sub-prune", pane], env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=5, check=False)

    def codex_name(self, session):
        """Codex 自己记的对话名,一行一条,后面的盖过前面的;只在文件变了时重读。"""
        for path in CODEX_INDEX.split(":"):
            try:
                stat = os.stat(path)
                if self.codex_read.get(path) == (stat.st_mtime_ns, stat.st_size):
                    continue
                with open(path, encoding="utf-8", errors="replace") as f:
                    for line in f:
                        try:
                            row = json.loads(line)
                            self.codex_names[row["id"]] = str(row["thread_name"])
                        except (ValueError, KeyError, TypeError):
                            continue
                self.codex_read[path] = stat.st_mtime_ns, stat.st_size
            except OSError:
                continue
        return self.codex_names.get(session, "")

    def names(self, table, talks, now):
        """窗口名。没人起过名字的、或现在的名字就是上次自动写的:跟着对话名走。
        人改过的不动,记下第一次看到的时刻(@name_at);之后又在 Claude 里 /rename 过,就改用那个。"""
        out, done = [], set()
        by_pane = {x.pane: x for x in talks if x.agent == "claude"}
        first = {}   # 窗口 → (名字, 人改的时刻):几个分屏都有对话时用第一个
        for x in self.att.panes.values():
            talk = by_pane.get(x.pane)
            if x.window in first:
                continue
            if talk and talk.title and (talk.asked or talk.renamed):
                first[x.window] = talk.title, talk.renamed
            elif x.codex_id and x.codex and self.codex_name(x.codex_id):
                first[x.window] = self.codex_name(x.codex_id), None
        for x in self.att.panes.values():
            if x.window in done or x.window not in table:
                continue
            done.add(x.window)
            title, renamed = first.get(x.window, ("", None))
            title = window_title(title, NAME_MAX if renamed else NAME_AUTO)
            free = x.name in SHELL_NAMES or x.name == x.auto
            if not free and not x.named_at.isdigit():
                out.append(("set-option", "-w", "-t", x.window, "@name_at", str(now)))
            elif title and (free or renamed and renamed > int(x.named_at)):
                if title != x.name:
                    out.append(("rename-window", "-t", x.window, "--", title))
                if title != x.auto:
                    out.append(("set-option", "-w", "-t", x.window, "@auto_name", title))
                if x.named_at:
                    out.append(("set-option", "-wu", "-t", x.window, "@name_at"))
        return out


# ---------- 给别的程序读的接口 ----------

def report(conf, machine, people, attention, table, talks, now, entries=(), ask_error=None):
    """quota-sidebar status 的内容,字段说明见 sidebar/interface.md。只加字段不改含义;非改不可时 schema 加 1。"""
    def limit_row(x):
        passed = x.reset is not None and x.reset <= now
        left = None if x.reset is None or passed else int(x.reset - now)
        elapsed = None if left is None else max(0, min(100, round((x.span - left) * 100 / x.span)))
        used = None if passed else x.used
        return {"id": x.id, "used_percent": used, "remaining_percent": None if used is None else max(0, 100 - used),
                "resets_at": x.reset, "resets_at_text": None if x.reset is None else reset_text(x.reset), "resets_in_seconds": left, "reset_passed": passed, "not_started": x.fresh, "window_seconds": x.span,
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
                        "seconds": None if x.since is None else max(0, int(now - x.since)), "subagents": x.subagents, "background_commands": x.shells,
                        "label": w.label, "tmux_session": w.session, "window_index": w.index, "window_name": w.name,
                        "window_id": x.window, "pane_id": x.pane, "session_id": x.id, "title": x.title, "cwd": x.cwd})
    asks = [{**{k: v for k, v in x.items() if k != "window_id"}, "waiting_seconds": max(0, int(now - x["asked_at"])),
             "due_at_text": None if x["due_at"] is None else reset_text(x["due_at"])} for x in entries]
    return {"schema": 1, "generated_at": now, "asks": asks, "asks_error": ask_error, "accounts": rows_of, "windows": windows if attention.ok else None,
            "claude_sessions": {"files": attention.files, "parsed": attention.parsed} if attention.ok else None,
            "host": {"cpu_percent": cpu, "memory_percent": mem, "io_wait_percent": io, "disk_percent": disk, "temperature_c": temp,
                     "disk2_busy_percent": (machine.second or (None, None))[0], "disk2_percent": (machine.second or (None, None))[1]}, "network": net}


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


def zone_text(offset):
    """时差写成 UTC、UTC+8;带分钟的太长,省掉 UTC,如 +5:30。不用 CST 这类缩写:好几个时区都叫 CST。"""
    minutes = round(offset / 60)
    if not minutes:
        return "UTC"
    hours, rest = divmod(abs(minutes), 60)
    text = ("+" if minutes > 0 else "-") + str(hours)
    return f"{text}:{rest:02d}" if rest else "UTC" + text


def frame_text(now, heads, machine, blocks, todo, small, title=""):
    """第一行:时刻、内容的校验和(没变侧栏就不用重画)、开头几行、机器几行、其中精简后留几行、对话几行、精简后几行、
    每个账号「全部行数/去掉标尺后/精简到底」。第二行:分隔线;然后各段依次排。
    开头每行是「分屏号 那条侧栏的第一行」,各侧栏只取自己那行;账号的行后面跟着精简到底时标题下面换上的行;
    对话先是每个一行的,再是精简的,每行是「要闪的格子 内容」。怎么拼、放不下时怎么精简由侧栏自己定(quota-sidebar.sh 的 fit)。"""
    heads = [f"{pane} {pad(line)}" for pane, line in sorted(heads.items())]
    sizes = [len(heads), len(machine), min(2, len(machine)), len(todo), len(small)]
    sizes = " ".join([str(x) for x in sizes] + [f"{len(b)}/{b.plain}/{1 + len(b.flat)}" for b in blocks])
    body = "".join(pad(x) + "\n" for x in [c(LINE, "─" * W), *heads, *machine, *[x for b in blocks for x in [*b, *b.flat]],
                                           *[f"{blink} {pad(line)}" for blink, line in [*todo, *small]]])
    return f"{now} {zlib.crc32((sizes + body + title).encode())} {sizes}\n{body}"   # title 另存文件,这里只让它变了也重画


LAST_ERROR = [""]


def complain():
    """报错写进错误日志;同一个错每 2 秒来一次,只记第一次。"""
    text = traceback.format_exc()
    if text != LAST_ERROR[0]:
        LAST_ERROR[0] = text
        print(time.strftime("%F %T"), text, file=sys.stderr, flush=True)


def safe_scan(attention, now):
    """对话这块依赖没有承诺的格式,出什么错都只丢这一块,不连累额度和机器状态。"""
    try:
        return attention.scan(now)
    except Exception:   # pylint: disable=broad-except
        complain()
        attention.parsed, attention.ok = 0, False
        return {}, []


def safe_marks(marks, table, talks, now):
    try:
        marks.update(table, talks, now)
    except Exception:   # pylint: disable=broad-except
        complain()


def once(folder):
    """打印一次就退出。带运行目录 = 给接口用的 JSON(没有侧栏开着时),只读那里记的「看过没有」。"""
    machine, conf = Machine(), load_conf()
    machine.read(conf["SIDEBAR_DISK2"])   # 先记一次起点,占比要隔一段才算得出
    time.sleep(0.2)
    machine.read(conf["SIDEBAR_DISK2"])
    now = int(os.environ.get("TMUX_CLAUDE_NOW") or time.time())
    set_timezone(conf)
    attention = Attention(folder, write=False)
    table, talks = safe_scan(attention, now)
    people = accounts(conf, now)
    entries, error, badges, title = pending(attention, table, talks)
    if folder:
        print(json.dumps(report(conf, machine, people, attention, table, talks, now, entries, error), ensure_ascii=False))
        return
    todo = [line for _, line in Attention.lines(table, talks, now, badges, error, conf["SIDEBAR_ASK_STYLE"])[0]]
    sep = [c(LINE, "─" * W)]
    quota = sum(quota_blocks(conf, people, now), [])
    head = [c(LINE, "──── ") + c(MUTED, "会话 ") + title + c(LINE, " ──")] if title else sep
    print("\n".join(pad(x) for x in machine.lines(conf) + sep + quota + (head + todo if todo or title else [])))


def watched(readers):
    """有没有侧栏开着:它们都对这个文件持共享锁,拿得到独占锁就是没有。"""
    try:
        fcntl.flock(readers, fcntl.LOCK_EX | fcntl.LOCK_NB)
        fcntl.flock(readers, fcntl.LOCK_UN)
        return False
    except OSError:
        return True


def main():
    os.umask(0o077)   # 窗口名、对话标题只给自己看
    if sys.argv[1] in ("--once", "--json"):
        once(sys.argv[2] if sys.argv[1] == "--json" else None)
        return
    if sys.argv[1] == "--marks":
        attention, now = Attention(None), int(os.environ.get("TMUX_CLAUDE_NOW") or time.time())
        Marks(attention).update(*attention.scan(now), now)
        return
    folder = sys.argv[1]
    lock = open(f"{folder}/collect.lock", "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        return   # 已经有一份在跑

    def stop(*_):
        """被结束时把画面文件带走:侧栏马上起新的,不用等旧画面过期(20 秒)。"""
        if os.path.exists(f"{folder}/frame"):
            os.unlink(f"{folder}/frame")
        os._exit(0)
    signal.signal(signal.SIGTERM, stop)
    readers = open(f"{folder}/readers", "a")
    machine, attention = Machine(), Attention(folder)
    marks = None if os.environ.get("QUOTA_SIDEBAR_NO_MARKS") else Marks(attention)   # 测试用:不动圆点和窗口名
    time.sleep(0.3)
    shown, titled = False, None
    up, up_at = "", None
    seen_by = True   # 有侧栏开着
    while True:
        conf = load_conf()
        if up_at is None or time.monotonic() - up_at > 300:
            up, up_at = uptime(), time.monotonic()
        set_timezone(conf)
        if seen_by:   # 只为底部圆点跑着的时候不测网络
            machine.tick_net(ping_hosts(conf))
        machine.read(conf["SIDEBAR_DISK2"])
        for _ in range(TICK // 2):   # 机器状态 6 秒一次;对话状态 2 秒一次,这样扫一眼就切走也算看过
            now = int(time.time())
            table, talks = safe_scan(attention, now)
            if marks:
                safe_marks(marks, table, talks, now)
            people = accounts(conf, now)
            heads = {pane: head_line(name, up) for pane, name in attention.heads.items()}
            entries, error, badges, title = pending(attention, table, talks)
            if title != titled:   # 先写它再写画面:侧栏看到画面变了才来读
                titled = title
                write_file(f"{folder}/asks-title", title + "\n")
            write_file(f"{folder}/frame", frame_text(now, heads, machine.lines(conf), quota_blocks(conf, people, now),
                                                     *attention.lines(table, talks, now, badges, error, conf["SIDEBAR_ASK_STYLE"]), title))
            write_file(f"{folder}/status.json", json.dumps(report(conf, machine, people, attention, table, talks, now, entries, error), ensure_ascii=False) + "\n")
            alone = attention.ok and not attention.clients
            if alone != os.path.exists(f"{folder}/idle"):   # 侧栏看到这个文件也放慢
                if alone:
                    write_file(f"{folder}/idle", "")
                else:
                    os.unlink(f"{folder}/idle")
            time.sleep(IDLE_TICK if alone else 2)
            if alone:
                break
            if not shown and machine.net_thread and not machine.net_thread.is_alive():
                shown = True   # 第一次测完马上显示,不等下一轮
                break
        seen_by = watched(readers)
        if not seen_by and not attention.clients:   # 没有侧栏开着,也没有人连着
            for name in ("frame", "idle"):   # 不留旧画面:再打开侧栏时马上起新的,不会先显示旧数
                if os.path.exists(f"{folder}/{name}"):
                    os.unlink(f"{folder}/{name}")
            return


if __name__ == "__main__":
    main()
