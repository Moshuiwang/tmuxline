#!/usr/bin/env python3
"""额度侧栏的后台:全机只跑一份,每 5 秒把整幅画面写成文件,各窗口的侧栏照着显示。

- 额度只读状态栏已有的缓存,不查接口。
- 延迟每分钟测一次:ping 北京,对 Google 和 Cloudflare 各一问一答。
- 所有侧栏都关掉后自己退出(侧栏运行时对 readers 文件持共享锁,拿得到独占锁就说明没人看了)。
用法:quota-sidebar-collect.py <运行目录>    常驻
     quota-sidebar-collect.py --once       打印一幅就退出(测试用,不测延迟)
测试用环境变量:TMUX_CLAUDE_DIR、TMUX_CODEX_STATE_DIR、TMUX_AGY_STATE_DIR、TMUX_CLAUDE_NOW(与状态栏脚本同名同义)。
"""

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
import unicodedata

HOME = os.path.expanduser("~")
CLAUDE_DIR = os.environ.get("TMUX_CLAUDE_DIR") or f"{HOME}/.claude"
CODEX_DIR = os.environ.get("TMUX_CODEX_STATE_DIR") or f"{HOME}/.local/state/tmux-codex-quota"
AGY_DIR = os.environ.get("TMUX_AGY_STATE_DIR") or f"{HOME}/.local/state/tmux-agy-quota"
CONF = f"{CLAUDE_DIR}/tmuxline.conf"

W = 14   # 与 quota-sidebar.sh 的 W 一致;14 = 7 天每天两个点
TICK, NET_EVERY = 5, 60
HOUR, DAY = 3600, 86400
RESET = "\033[0m"
TEXT, MUTED, DIM, LINE = "#cdd6f4", "#7f849c", "#6c7086", "#45475a"
DOT, NOW = "#585b70", "#ffffff"
GREEN, YELLOW, RED = "#a6c98b", "#e4b35e", "#df8896"
CLAUDE, CODEX, AGY = "#fab387", "#89b4fa", "#a6e3a1"

SIGNAL = "\U000f08bf\U000f08bc\U000f08bd\U000f08be"   # 信号塔:空、1 格、2 格、3 格
WORLD = {"GGL": ("www.google.com", "/generate_204"), "CF": ("www.cloudflare.com", "/cdn-cgi/trace")}

DEFAULTS = {
    "TIMEZONE": "UTC", "USED_YELLOW": 50, "USED_RED": 80, "STALE_DIM": 1800,
    "SIDEBAR_CLAUDE": "Claude", "SIDEBAR_CODEX": "Codex", "SIDEBAR_CODEX2": "Codex 2", "SIDEBAR_AGY": "AGY",
    "SIDEBAR_PING": "ali-bj",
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
                elif value or key == "SIDEBAR_PING":
                    conf[key] = value
    except (OSError, UnicodeDecodeError):
        pass
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9.:-]*", conf["SIDEBAR_PING"]):
        conf["SIDEBAR_PING"] = ""
    return conf


# ---------- 排版 ----------

def c(color, text):
    r, g, b = (int(color[i:i + 2], 16) for i in (1, 3, 5))
    return f"\033[38;2;{r};{g};{b}m{text}{RESET}"


def width(text):
    plain = re.sub(r"\033\[[0-9;]*m", "", text)
    return sum(2 if unicodedata.east_asian_width(ch) in "WF" else 1 for ch in plain)


def ends(left, right=""):
    return left + " " * max(0, W - width(left) - width(right)) + right


def cut(text, room):
    while width(text) > room:
        text = text[:-1]
    return text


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
    if not cells or not cells[0].isdigit():
        return None
    row = []
    for cell in cells[:columns]:
        cell = cell.split(".")[0]
        row.append(int(cell) if re.fullmatch(r"[0-9]+", cell) else None)
    return row + [None] * (columns - len(row))


def accounts(conf, now):
    """返回 [(名字, 颜色, 时刻, 5h%, 5h重置, 周%, 周重置)];时刻为 None 表示没数据。"""
    out = []

    def add(name, color, row, h5, week):
        if row is None or now - row[0] > DAY:
            out.append((name, color, None, None, None, None, None))
            return
        out.append((name, color, row[0], *h5, *week))

    api = read_row(f"{CLAUDE_DIR}/tmux-claude-usage-api.dat", 11)
    old = read_row(f"{CLAUDE_DIR}/tmux-claude-usage.dat", 5)
    row = api
    if old and (api is None or (now - api[0] > 900 and old[0] > api[0])):   # 接口数据过期时用 Claude 自己写的那份,取较新的
        row = old + [None] * 6
    r = row or [0] + [None] * 10
    add(conf["SIDEBAR_CLAUDE"], CLAUDE, row, r[1:3], r[3:5])

    for name, folder, home in ((conf["SIDEBAR_CODEX"], CODEX_DIR, ".codex"),
                               (conf["SIDEBAR_CODEX2"], CODEX_DIR + "-2", ".codex-2")):
        row = read_row(f"{folder}/tmux-codex-usage.dat", 7)
        if row is None and not os.path.exists(f"{HOME}/{home}/auth.json"):
            continue   # 这台机器没登录这个账号
        r = row or [0] + [None] * 6
        h5 = r[1:3]
        if h5[0] is not None and h5 == r[3:5]:   # 老数据把 7 天误写成 5 小时,与状态栏同样处理
            h5 = [None, None]
        add(name, CODEX, row, h5, r[3:5])

    row = read_row(f"{AGY_DIR}/tmux-agy-usage.dat", 15)
    if row or os.path.exists(AGY_DIR):
        r = row or [0] + [None] * 14
        # 三个周额度只放用得最多的;已过重置时刻的不参与比较
        best = max(range(3), key=lambda i: (-1 if r[3 + 2 * i] is None or (r[4 + 2 * i] or 0) <= now else r[3 + 2 * i]))
        name = conf["SIDEBAR_AGY"]
        if r[3 + 2 * best] is not None:
            name += " " + ("3p", "Ar", "Gm")[best]
        add(name, AGY, row, r[1:3], r[3 + 2 * best:5 + 2 * best])
    return out


def left_text(reset, now, week):
    """离重置还有多久。5 小时额度精确到分钟;周额度只写天数(四舍五入),不足 1 天写小时。"""
    minutes = max(1, (reset - now + 30) // 60)
    if minutes < 60:
        return f"{minutes}m"
    if not week:
        return f"{minutes // 60}h{minutes % 60}m"
    return f"{minutes // 60}h" if minutes < 1440 else f"{days_left(reset, now)}天"


def days_left(reset, now):
    return (reset - now + DAY // 2) // DAY if reset - now >= DAY else 0


def track(used, reset, now, color, stale, unit, units):
    """标尺,每天(每小时)两段:实心 = 已用,空心 = 没用,白色那段 = 现在;白色右边每两段就是还剩一天(一小时)。"""
    n = units * 2
    if used is None or (reset is not None and reset <= now):
        return c(LINE, "\u25b1" * n)
    here = None if reset is None else max(0, min(n - 1, (units * unit - reset + now) * 2 // unit))
    out = ""
    for i in range(n):
        full = (i + 0.5) * 100 / n <= used
        shade = (MUTED if stale else NOW) if i == here else (DIM if stale else color) if full else DOT
        out += c(shade, "\u25b0" if full else "\u25b1")
    return out


def used_text(used, color, stale, conf):
    shown = DIM if stale else level(used, conf["USED_YELLOW"], conf["USED_RED"])
    return c(DIM if stale else color, pie(used)) + c(shown, f"{min(used, 999):3d}%")


def quota_line(used, reset, now, color, stale, conf, week):
    if used is None or (reset is not None and reset <= now):
        return ends(c(DIM, "\U000f0130  --"), c(DIM, "--" if used is None else "已重置"))
    return ends(used_text(used, color, stale, conf),
                c(DIM if stale else MUTED, left_text(reset, now, week) if reset is not None else "--"))


def quota_blocks(conf, now):
    blocks = []
    for name, color, ts, p5, r5, p7, r7 in accounts(conf, now):
        left, _, right = name.partition(" ")
        if ts is None:
            blocks.append([ends(c(DIM, cut(left, W - 6)), c(RED, "没数据")), "", "", "", ""])
            continue
        gap = now - ts
        stale = gap > conf["STALE_DIM"]
        note = c(YELLOW, ago(gap)) if stale else c(MUTED, cut(right, W - 2))
        title = ends(c(DIM if stale else color, cut(left, W - width(note) - (0 if stale else 1))), note)
        blocks.append([title,
                       quota_line(p5, r5, now, color, stale, conf, False),
                       quota_line(p7, r7, now, color, stale, conf, True),
                       track(p5, r5, now, color, stale, HOUR, 5),
                       track(p7, r7, now, color, stale, DAY, 7)])
    return blocks


# ---------- 机器和网络 ----------

class Machine:
    def __init__(self):
        self.cpu_prev = self.cpu_now()
        self.net = {}       # 名字 → 毫秒;False 不通;没有这个名字 = 还没测完
        self.link = None    # 北京那条线:True 走 Tailscale 直连,False 走 Tailscale 绕中转,None 不走 Tailscale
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
        """一问一答两次,取较快的(不量建连接,见 product.md)。"""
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

    def measure_net(self, host):
        def run(name, measure, *args):
            ms, good = measure(*args)
            self.history[name] = (self.history.get(name, []) + [good])[-10:]
            self.net[name] = ms

        targets = [(name, self.ask, *where) for name, where in WORLD.items()]
        if host:
            targets.append(("BJ", self.ping, host))
        jobs = [threading.Thread(target=run, args=t, daemon=True) for t in targets]
        for job in jobs:
            job.start()
        for job in jobs:
            job.join()
        self.link = self.tailscale_link(host) if host else None   # 放在 ping 之后问,这时线路是刚用过的

    def tick_net(self, host):
        if time.monotonic() - self.net_at >= NET_EVERY or not self.net_at:
            if self.net_thread is None or not self.net_thread.is_alive():
                self.net_at = time.monotonic()
                self.net_thread = threading.Thread(target=self.measure_net, args=(host,), daemon=True)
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
            right = c(level(ms, yellow, red), f"{ms}ms" if ms < 1000 else f"{ms / 1000:.1f}s")
        mark = c(GREEN if self.link else YELLOW, "\u1d40") if name == "BJ" and self.link is not None else ""
        return ends(c((RED, RED, YELLOW, GREEN)[bars], SIGNAL[bars]) + " " + c(MUTED, name) + mark, right)

    def lines(self, conf):
        cpu, mem, disk, temp = self.cpu(), self.memory(), self.disk(), self.temperature()
        t = "  --" if temp is None else f"{temp:3d}°"
        out = [
            ends(c("#89b4fa", "\U000f061a") + c(level(cpu, 80, 90, TEXT), f"{cpu:3d}%"),
                 c("#cba6f7", "\U000f035b") + c(level(mem, 80, 90, TEXT), f"{mem:3d}%")),
            ends(c("#f9e2af", "\U000f02ca") + c(level(disk, 80, 90, TEXT), f"{disk:3d}%"),
                 c("#fab387", "\U000f050f") + c(level(temp or 0, 75, 85, TEXT), t)),
        ]
        if conf["SIDEBAR_PING"]:
            out.append(self.net_line("BJ", 600, 1000))
        out += [self.net_line(name, 200, 800) for name in WORLD]
        return out


# ---------- 画面 ----------

def frames(machine, now):
    """两幅:完整的,和去掉机器网络的(窗口矮时用)。"""
    conf = load_conf()
    if os.environ.get("TZ") != conf["TIMEZONE"]:
        os.environ["TZ"] = conf["TIMEZONE"]
        time.tzset()
    sep = c(LINE, "─" * W)
    blocks = quota_blocks(conf, now)
    quota = []
    for block in blocks:
        quota += block + [""]
    quota = quota[:-1]
    return [machine.lines(conf) + [sep] + quota, quota]


def pad(line):
    return line + " " * max(0, W - width(line))


def write_frames(folder, now, both):
    for i, lines in enumerate(both):
        tmp = f"{folder}/frame.{i}.tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(f"{now}\n" + "".join(pad(x) + "\n" for x in lines))
        os.replace(tmp, f"{folder}/frame.{i}")


def main():
    machine = Machine()
    if sys.argv[1:] == ["--once"]:
        time.sleep(0.2)
        now = int(os.environ.get("TMUX_CLAUDE_NOW") or time.time())
        print("\n".join(pad(x) for x in frames(machine, now)[0]))
        return
    folder = sys.argv[1]
    lock = open(f"{folder}/collect.lock", "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        return   # 已经有一份在跑
    readers = open(f"{folder}/readers", "a")
    time.sleep(0.3)
    shown = False
    while True:
        machine.tick_net(load_conf()["SIDEBAR_PING"])
        now = int(time.time())
        write_frames(folder, now, frames(machine, now))
        for _ in range(TICK):
            time.sleep(1)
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
