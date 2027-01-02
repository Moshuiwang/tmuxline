#!/usr/bin/env python3
"""待定单浮窗:由 quota-sidebar popup 放进 tmux 的 display-popup 里跑。用法:quota-sidebar-popup.py <客户端>
↑↓ 选,回车或数字打开,d 按两次划掉(调 tk-ask drop,自己不改文件),q 关闭。
划掉是不能撤的:按住 d 不算两次;划掉返回、重画之前敲的键一律丢掉;换了一条要重新按两次。
下面另有一段「那边在做什么」:tk-ask recap 取的会话小结,后台取,不卡按键;小结只作提示。
打开:会话还开着就切过去;关了就在新窗口、原目录里 claude --resume;Issue 和没有会话的给链接,可以新开一个会话。
待定单里的字只当数据:不拼进命令;会话号、编号在 sidebar_asks.py 里先校验过。"""

import glob
import importlib.util
import json
import os
import select
import shutil
import subprocess
import sys
import termios
import threading
import time
import tty

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.realpath(__file__))
spec = importlib.util.spec_from_file_location("quota_collect", f"{HERE}/quota-sidebar-collect.py")
q = importlib.util.module_from_spec(spec)
spec.loader.exec_module(q)
asks = q.sidebar_asks

SOURCE_NAME = {"session": "会话", "issue": "Issue", "recheck": "回看"}
# 新窗口里跑 claude:退出后撤掉「正在恢复」的记号、留一个 shell,出了错看得见。命令和参数都按位置传,不拼字符串
WRAP = '"${@:2}"; "$1" set -pu @quota_sidebar_resume 2>/dev/null; exec "${SHELL:-bash}"'


def find_command(env, conf_value, name):
    """(可执行文件, 出错说明)。环境变量 → tmuxline.conf → PATH → ~/.local/bin;指定了却用不了就直说,不悄悄换一个。"""
    chosen = os.environ.get(env) or conf_value
    if chosen:
        chosen = os.path.expanduser(chosen)
        if os.path.isfile(chosen) and os.access(chosen, os.X_OK):
            return chosen, None
        return None, f"指定的 {name} 不能执行:{chosen}"
    local = os.path.expanduser(f"~/.local/bin/{name}")
    found = shutil.which(name) or (local if os.access(local, os.X_OK) else None)
    return found, None if found else f"找不到 {name}"


RECAP_TIMEOUT = 2
DROP_REASON = "在浮窗里划掉"   # tk-ask 在会话环境里划掉必须带原因;tmux 服务端可能带着那个环境变量,一律带上
REPEAT = 0.12   # 两下 d 挨得比这还近,当作按住不放的连发(键盘连发一般每 30–90 毫秒一下)
VANISH = 1.5    # 选中的那条刚从单子上消失,这么久内的回车、数字不作数


def recap_age(seconds):
    seconds = max(0, seconds)
    if seconds < 3600:
        return f"{seconds // 60} 分钟前"
    return f"{seconds // 3600} 小时前" if seconds < 86400 else f"{seconds // 86400} 天前"


def read_recap(command, ask_id):
    """(小结, 时刻);没有、超时、输出认不出都是 None:这只是提示,不打扰人。"""
    try:
        done = subprocess.run([command, "recap", ask_id, "--json"], capture_output=True, text=True, errors="replace",
                              timeout=RECAP_TIMEOUT, stdin=subprocess.DEVNULL)
        data = json.loads(done.stdout) if done.returncode == 0 and done.stdout.strip() else None
        text, at = asks.text(data["text"]), asks.moment(data["at"])
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError, RecursionError):
        return None
    return (text, at) if text and at else None


def running_somewhere(session):
    """有没有活着的 Claude 进程的会话记录里提到这个会话号(别的 tmux、tmux 外面、格式变了读不懂的都算)。"""
    for file in glob.glob(f"{q.SESSIONS}/*.json"):
        pid = os.path.basename(file)[:-5]
        if not (pid.isdigit() and os.path.exists(f"/proc/{pid}")):
            continue
        try:
            with open(file, encoding="utf-8", errors="replace") as f:
                if f'"{session}"' in f.read(65536):
                    return True
        except OSError:
            continue
    return False


class Popup:
    def __init__(self, client):
        self.client = client
        self.entries, self.error, self.ok = [], None, False
        self.at, self.key = 0, None   # 选中第几条、是哪一条(单子变了跟着它走)
        self.top = 0
        self.armed = None   # 按过一次 d 的那条
        self.last_d = self.vanished = float("-inf")   # 上一下 d、选中项上次凭空消失的时刻
        self.flush = False   # 刚划过:重画之后把积压的按键丢掉
        self.detail = None   # 正在看链接的那条
        self.message = ""
        self.recaps = {}   # (编号, 提问时刻) → (小结, 时刻) 或 None(还在取、或没有);同一条只取一次
        self.wake, self.woken = os.pipe()   # 小结取回来了,叫主循环重画
        self.conf = q.load_conf()
        self.att = q.Attention(None, write=False)

    def tmux(self, *args):
        """(成没成, 输出)。"""
        try:
            done = subprocess.run([self.att.tmux, "-S", self.att.sock, *args], capture_output=True, text=True, timeout=5)
        except (OSError, subprocess.SubprocessError, UnicodeDecodeError):
            return False, ""
        return done.returncode == 0, done.stdout.strip()

    def reload(self):
        self.conf = q.load_conf()
        q.set_timezone(self.conf)
        table, talks = q.safe_scan(self.att, int(time.time()))
        self.ok = self.att.ok
        self.entries, self.error, _, _ = q.pending(self.att, table, talks)
        keys = [self.key_of(x) for x in self.entries]
        if self.key and self.key not in keys:
            self.vanished = time.monotonic()
        self.at = keys.index(self.key) if self.key in keys else max(0, min(self.at, len(keys) - 1))
        self.key = keys[self.at] if keys else None

    @staticmethod
    def key_of(x):
        return x["id"], x["kind"], x["session_id"]

    def move(self, to):
        if self.entries:
            self.at = max(0, min(to, len(self.entries) - 1))
            self.key = self.key_of(self.entries[self.at])

    # ---------- 会话小结 ----------

    def recap_lines(self, x, cols, now):
        """选中这条的小结,最多三行;没取过就起一个后台线程去取,这次先不显示。找不到 tk-ask 就写明原因和办法。"""
        if not x["id"]:
            return []
        command, why = find_command("TK_ASK", self.conf["SIDEBAR_TK_ASK"], "tk-ask")
        if not command:
            return [q.c(q.YELLOW, self.fit(f"看不了小结、划不了:{why}", cols - 2)),
                    q.c(q.MUTED, self.fit("在 ~/.local/bin 建链接,或在 tmuxline.conf 写 SIDEBAR_TK_ASK=路径", cols - 2))]
        if not x["session_id"]:
            return []
        key = x["id"], x["asked_at"]
        if key not in self.recaps:
            self.recaps[key] = None

            def fetch():
                self.recaps[key] = read_recap(command, key[0])
                os.write(self.woken, b".")
            threading.Thread(target=fetch, daemon=True).start()
        if not self.recaps[key]:
            return []
        text, at = self.recaps[key]
        before = ",提问前" if at < x["asked_at"] else ""
        full = f"那边在做什么({recap_age(now - at)}的小结{before}):{text}"
        lines = self.wrap(full, cols - 2, 3)
        if sum(len(line) for line in lines) < len(full):
            lines[-1] = self.fit(lines[-1] + "……", cols - 2)
        return [q.c(q.MUTED, line) for line in lines]

    # ---------- 打开、划掉 ----------

    def switch(self, pane):
        done, _ = self.tmux("switch-client", "-c", self.client, "-t", pane)
        if not done:
            self.message = "切不过去:那个窗口可能刚关掉"
        return done

    def new_window(self, cwd, args, resume=None):
        """在当前会话开新窗口跑 claude,并切过去。成了返回 True。"""
        claude, why = find_command("QUOTA_SIDEBAR_CLAUDE_BIN", self.conf["SIDEBAR_CLAUDE_BIN"], "claude")
        if not claude:
            self.message = why + ";在 ~/.claude/tmuxline.conf 写 SIDEBAR_CLAUDE_BIN=路径"
            return False
        _, session = self.tmux("display-message", "-p", "-c", self.client, "#{session_id}")
        # -c 会被 tmux 当格式展开,# 要写成 ##;末尾的分号会被当成下一条命令
        start = cwd.replace("#", "##")
        if start.endswith(";"):
            start = start[:-1] + "\\;"
        done, pane = self.tmux("new-window", "-d", "-P", "-F", "#{pane_id}", "-t", f"{session}:", "-c", start, "--",
                               "bash", "-c", WRAP, "quota-sidebar", self.att.tmux, claude, *args)
        if not done:
            self.message = "开不了新窗口"
            return False
        if resume:
            self.tmux("set-option", "-p", "-t", pane, "@quota_sidebar_resume", resume)
        return self.switch(pane)

    def resume(self, x):
        sid = x["session_id"]
        if not self.ok:
            self.message = "问不到 tmux,不知道它是不是还开着,先不恢复"
            return False
        done, out = self.tmux("list-panes", "-a", "-F", "#{pane_id} #{@quota_sidebar_resume}")
        for line in out.splitlines() if done else []:
            pane, _, found = line.partition(" ")
            if found == sid:   # 刚恢复过、Claude 还没登记:切过去,不再开第二个
                return self.switch(pane)
        if running_somewhere(sid):
            self.message = "这个会话还开着,但不在这个 tmux 里,不重复恢复"
            return False
        cwd = x["cwd"]
        if not cwd or not os.path.isdir(cwd):
            self.message = f"原来的目录不在了,没有恢复。会话号 {sid}"
            return False
        return self.new_window(cwd, ["--resume", sid], resume=sid)

    def still_there(self):
        """要打开之前重读一遍:选中的那条刚没了就只提示,不去打开顶上来的另一条。"""
        self.reload()
        if time.monotonic() - self.vanished < VANISH:
            self.message = "这条刚刚没了"
            return False
        return True

    def open(self):
        """返回 True = 事办完了,关浮窗。"""
        if not self.entries:
            return False
        x = self.entries[self.at]
        if x["pane_id"]:
            return self.switch(x["pane_id"])
        if x["source"] != "issue" and x["session_id"]:
            return self.resume(x)
        self.detail = self.key_of(x)
        return False

    def drop(self):
        now = time.monotonic()
        repeat, self.last_d = now - self.last_d < REPEAT, now
        if repeat or not self.entries:
            return
        x = self.entries[self.at]
        if not x["id"]:
            self.message = "这条不能划:回那个窗口答了就没了"
            return
        if self.armed != self.key_of(x):
            self.armed = self.key_of(x)
            self.message = f"再按一次 d 划掉 {x['id']}"
            return
        self.armed = None
        if select.select([0], [], [], REPEAT)[0]:   # 第二下后面紧跟着又来了键:是按住不放,不是按了两次
            self.message, self.flush = "按得太连,没有划掉;松开后重新按两次 d", True
            return
        self.run_drop(x["id"])
        # tk-ask 跑着的时候敲的键不算数;还按着的 d 也接着当连发
        self.flush, self.last_d = True, time.monotonic()

    def run_drop(self, ask_id):
        command, why = find_command("TK_ASK", self.conf["SIDEBAR_TK_ASK"], "tk-ask")
        if not command:
            self.message = why + ",没有划掉;在 ~/.local/bin 建链接,或在 tmuxline.conf 写 SIDEBAR_TK_ASK=路径"
            return
        try:
            done = subprocess.run([command, "drop", ask_id, "--reason", DROP_REASON], capture_output=True, text=True, errors="replace",
                                  timeout=15, stdin=subprocess.DEVNULL)
        except (OSError, subprocess.SubprocessError):
            self.message = f"tk-ask 没跑成,{ask_id} 可能没划掉"
            return
        if done.returncode:
            self.message = f"没划掉({done.returncode}):{asks.text((done.stderr or done.stdout).strip().partition(chr(10))[0], 100)}"
        else:
            self.message = f"已划掉 {ask_id}"
        self.reload()
        self.vanished = float("-inf")   # 自己划掉的,不算凭空消失

    # ---------- 画 ----------

    @staticmethod
    def fit(text, room):
        if q.width(text) <= room:
            return text
        return q.cut(text, max(0, room - 1)) + "…" if room > 0 else ""

    @staticmethod
    def wrap(text, room, most):
        lines = []
        while text and len(lines) < most:
            head = q.cut(text, room) or text[:1]
            lines.append(head)
            text = text[len(head):]
        return lines

    def entry_lines(self, n, x, cols, now):
        """一条两行;第二个返回值 = 有没有截短。"""
        chosen = n == self.at
        age = q.ago(now - x["asked_at"])[:-1]
        if x["kind"] != "ask":
            source = "弹窗" if x["kind"] == "asking" else "批准"
        else:
            source = SOURCE_NAME[x["source"]] + ("(已关)" if x["source"] == "session" and not x["window_id"] else "")
        meta = f"{source} · {age}"
        head = f"{'▶' if chosen else ' '}{n + 1:>2} {x['id'] or '-':<4} "
        room = cols - q.width(head) - 1
        if room - q.width(meta) - 2 < 16:   # 太窄:先舍右边
            meta = ""
        room -= q.width(meta) + 2 if meta else 0
        label = self.fit(x["label"], max(4, room // 4))
        question = f"{label}  {x['question']}" if label else x["question"]
        shown = self.fit(question, room)
        first = q.c(q.TEXT if chosen else q.MUTED, head)
        first += q.bold(q.c(q.TEXT, shown)) if chosen else q.c(q.TEXT, shown)
        first += " " * max(0, cols - q.width(head) - q.width(shown) - q.width(meta) - 1) + q.c(q.DIM, meta)

        parts = []
        if x["class"] == "unclear":
            parts.append((q.MUTED, "? 像在问,没说清"))
        if x["class"] == "due":
            when = q.reset_text(x["due_at"]) if x["due_at"] else "到点"
            parts.append((q.DUE, f"{when} 按建议做"))
        if x["suggest"]:
            parts.append((q.SUGGEST, f"建议 {x['suggest']}"))
        if x["if_silent"]:
            parts.append((q.MUTED, f"不答 {x['if_silent']}"))
        if x["kind"] != "ask":
            parts.append((q.MUTED, "回那个窗口答"))
        left, second, cut = cols - 10, [], shown != question
        for color, text in parts:
            if second:
                left -= 3
            fitted = self.fit(text, left)
            cut = cut or fitted != text
            if not fitted:
                break
            second.append(q.c(color, fitted))
            left -= q.width(fitted)
        return [first, " " * 9 + q.c(q.DIM, " · ").join(second)], cut

    def frame(self, cols, rows):
        now = int(time.time())
        foot = [q.c(q.YELLOW, self.fit(self.message, cols - 1))]
        if self.detail:
            x = next((x for x in self.entries if self.key_of(x) == self.detail), None)
            if x is None:
                self.detail = None
            else:
                body = [q.bold(q.c(q.TEXT, line)) for line in self.wrap(f"{x['id']} {x['label']}  {x['question']}", cols - 2, 6)]
                body += [q.c(q.SUGGEST, line) for line in self.wrap(f"建议 {x['suggest']}", cols - 2, 4) if x["suggest"]]
                body += [q.c(q.MUTED, line) for line in self.wrap(f"不答 {x['if_silent']}", cols - 2, 4) if x["if_silent"]]
                # 链接不截断:超宽的分行写全
                body += [""] + ([q.c(q.BLUE, line) for line in self.wrap(x["url"], cols - 2, 20)] if x["url"] else [q.c(q.MUTED, "没有链接,也没有可恢复的会话")])
                keys = q.c(q.DIM, self.fit("n 新开会话 · q 返回", cols - 1))
                recap = self.recap_lines(x, cols, now)
                body += [""] + recap if recap else []
                return body[:max(0, rows - 2)] + [""] * max(0, rows - 2 - len(body)) + foot + [keys]
        top = [q.c(q.ASK, self.fit(f"{self.error},下面可能不全", cols - 1))] if self.error else []
        foot.append(q.c(q.DIM, self.fit("↑↓ 选 · 回车/数字 打开 · d d 划掉 · q 关闭", cols - 1)))
        if not self.entries:
            body = top + [q.c(q.MUTED, "" if self.error else "没有待定的事")]
            return body + [""] * max(0, rows - len(body) - len(foot)) + foot
        # 选中的那条被截短了,就在下面写全
        more = []
        x = self.entries[self.at]
        if self.entry_lines(self.at, x, cols, now)[1]:
            text = x["question"] + (f" | 建议 {x['suggest']}" if x["suggest"] else "") + (f" | 不答 {x['if_silent']}" if x["if_silent"] else "")
            more = [q.c(q.LINE, "─" * (cols - 1))] + [q.c(q.TEXT, line) for line in self.wrap(text, cols - 2, max(1, min(6, rows // 3)))]
        recap = self.recap_lines(x, cols, now)
        if recap:
            more += ([] if more else [q.c(q.LINE, "─" * (cols - 1))]) + recap
        more = more[:max(0, rows - len(top) - len(foot) - 2)]   # 至少给列表留一条
        space = rows - len(top) - len(foot) - len(more)
        page = max(1, space // 2)
        self.top = max(min(self.top, self.at), self.at - page + 1)
        self.top = max(0, min(self.top, len(self.entries) - page))
        body = top[:]
        for n, x in enumerate(self.entries[self.top:self.top + page], self.top):
            body += self.entry_lines(n, x, cols, now)[0]
        return body + [""] * max(0, rows - len(body) - len(foot) - len(more)) + more + foot

    # ---------- 按键 ----------

    def press(self, key):
        """返回 True = 关浮窗。"""
        if key != "d":
            self.last_d = float("-inf")   # 中间隔了别的键,就不是按住 d
            if self.armed:
                self.armed, self.message = None, ""
        if self.detail:
            x = next((x for x in self.entries if self.key_of(x) == self.detail), None)
            if key in ("q", "esc", "left") or x is None:
                self.detail = None
            elif key == "n":
                cwd = x["cwd"] if x["cwd"] and os.path.isdir(x["cwd"]) else os.path.expanduser("~")
                return self.new_window(cwd, [])
            return False
        if key in ("q", "esc", "\x03"):
            return True
        if key != "d":
            self.message = ""
        if key in ("up", "k"):
            self.move(self.at - 1)
        elif key in ("down", "j"):
            self.move(self.at + 1)
        elif key in ("\r", "\n"):
            return self.still_there() and self.open()
        elif len(key) == 1 and key in "123456789" and int(key) <= len(self.entries):
            if not self.still_there():
                return False
            self.move(int(key) - 1)
            return self.open()
        elif key == "d":
            self.drop()
        return False


ARROWS = {"\x1b[A": "up", "\x1bOA": "up", "\x1b[B": "down", "\x1bOB": "down", "\x1b[D": "left", "\x1bOD": "left"}


def keys(data):
    while data:
        if data[0] == "\x1b" and len(data) > 1:
            size = next((i + 1 for i in range(2, len(data)) if data[i].isalpha() or data[i] == "~"), len(data))
            yield ARROWS.get(data[:size], "")
            data = data[size:]
        else:
            yield "esc" if data[0] == "\x1b" else data[0]
            data = data[1:]


def main():
    popup = Popup(sys.argv[1] if len(sys.argv) > 1 else "")
    saved = termios.tcgetattr(0)
    tty.setraw(0)
    out = sys.stdout
    out.write("\033[?25l\033[?7l\033[2J")
    try:
        popup.reload()
        last, loaded = None, time.monotonic()
        while True:
            cols, rows = os.get_terminal_size()
            lines = popup.frame(cols, rows)[:rows]
            screen = "".join(f"\033[{i + 1};1H{line}\033[0m\033[K" for i, line in enumerate(lines)) + "\033[J"
            if screen != last:
                last = screen
                out.write(screen)
                out.flush()
            if popup.flush:   # 新画面出来之后才接受下一次按键
                termios.tcflush(0, termios.TCIFLUSH)
                popup.flush = False
            ready = select.select([0, popup.wake], [], [], 2)[0]
            if popup.wake in ready:
                os.read(popup.wake, 64)
            if 0 in ready:
                data = os.read(0, 256).decode("utf-8", errors="replace")
                if not data:
                    return
                for key in keys(data):
                    if popup.press(key):
                        return
                    if popup.flush:   # 刚划过:这一批里剩下的键不处理
                        break
            if time.monotonic() - loaded >= 2:
                popup.reload()
                loaded = time.monotonic()
    finally:
        out.write("\033[?25h\033[?7h\033[0m")
        out.flush()
        termios.tcsetattr(0, termios.TCSADRAIN, saved)


if __name__ == "__main__":
    main()
