#!/usr/bin/env python3
"""额度侧栏排版的极限测试:把会变长的地方全取极端值,再放进真的 tmux 里量一遍宽度。
用法:sidebar_limits.py <quota-sidebar-collect.py> [--show]"""
import importlib.util
import itertools
import os
import random
import re
import subprocess
import sys
import tempfile
import time

spec = importlib.util.spec_from_file_location("q", sys.argv[1])
q = importlib.util.module_from_spec(spec)
spec.loader.exec_module(q)
os.environ["TZ"] = "Asia/Shanghai"
time.tzset()
NOW, W = 1798109670, q.W
clean = lambda s: re.sub(r"\033\[[0-9;]*m", "", s)
seen, bad = {}, []


def check(what, line):
    seen.setdefault(clean(line), (what, line))
    if q.width(line) != W and clean(line).strip():
        bad.append((what, clean(line), q.width(line)))


USED = [None, 0, 1, 9, 10, 50, 80, 99, 100, 101, 999, 1000, 10**12]
LEFT = [None, -10**9, -1, 0, 1, 59, 3599, 3600, 17999, 18000, 86399, 86400, 604800, 691200, 691201, 10**15]
AGE = [0, 1800, 1801, 3599, 3600, 86399, 86400, 86401, 10**9, -500]
NAMES = ["Claude 20x", "Claude", "A", "Someone-Enterprise Business", "ABCDEFGHIJKLMNOPQRST", "我的克劳德账号 企业版套餐",
         "X 一二三四五六七八九十", "名 " + "长" * 40, "e\u0301" * 8 + " Pro", "Codex  2"]
conf = dict(q.DEFAULTS)
random.seed(1)
cases = [(u, l, 0, "Claude 20x") for u, l in itertools.product(USED, LEFT)]
cases += [(100, 200000, a, n) for a, n in itertools.product(AGE, NAMES)]
cases += [tuple(random.choice(x) for x in (USED, LEFT, AGE, NAMES)) for _ in range(3000)]
for used, left, age, name in cases:
    reset = None if left is None else NOW + left
    conf["SIDEBAR_CLAUDE"] = name
    q.read_row = lambda path, n, a=age, u=used, r=reset: ([NOW - a, u, r, u, r, u, r] + [None] * 10)[:n] if "claude-usage-api" in path else None
    for block in q.quota_blocks(conf, q.accounts(conf, NOW), NOW):
        for line in block:
            check(f"已用 {used} 剩 {left} 旧 {age} 名字 {name}", line)

# 对话名字也取极端值
Q = q.Attention
for name, index in itertools.product(["ops", "很长的中文窗口名字", "x" * 50, "🇹🇿旗", "锦书👀", "💁-R1", "", "a|b"], ["3", "12", "123", "Mb", "M"]):
    for state, old in (("asking", 0), ("approval", 99999), ("your_turn", 10**7), ("your_turn", 700)):
        table = {"@1": q.Window(index, name, "s", 1)}
        work, todo, _ = Q.lines(table, [q.Talk("claude", "s", "@1", "%1", state, NOW - old, False, 0, "", "", "")], NOW)
        if work or len(todo) != 1:
            bad.append((f"对话 {index}{name} {state}", str(work), len(todo)))
        for line in todo:
            check(f"对话 {index}{name} {state}", line)

for n in (1, 6, 7, 8, 14, 15, 30, 200):   # 很多窗口同时在干活:最多两行,写出来的加上 +几个 = 总数
    for mark in ("", "\u00b9", "\u2079\u207a"):
        table = {f"@{i}": q.Window(str(i + 1) if i < 20 else "Mab"[:2 + i % 2], "x", "s", i) for i in range(n)}
        work, *_ = Q.lines(table, [q.Talk("claude", str(i), f"@{i}", f"%{i}", "working", NOW, True, 0, mark, "", "") for i in range(n)], NOW)
        words = clean(" ".join(work)).split()
        rest = int(words.pop()[1:]) if words[-1].startswith("+") else 0
        if len(work) > 2 or len(words) + rest != n:
            bad.append((f"在干活 {n}{mark}", clean(" ".join(work)), len(words) + rest))
        for line in work:
            check(f"在干活 {n}", line)

for name in NAMES + ["", "🇹🇿tz", "👀" * 9, "很长的会话名字啊啊"]:
    for up in ("", "1M", "23H", "100Y"):
        check(f"会话 {name} {up}", q.head_line(name, up))

# 按窗口编号排;去留次序:卡住 → 没看过 → 看过;看过的灰点;同一窗口别处已列就不重复;没提过问的不列;后台还在跑的和在干活的一排
def talk(i, state, old, seen=False, asked=True):
    return q.Talk("claude", f"{i}-{old}", f"@{i}", f"%{i}", state, NOW - old, seen, 0, "", "", "", asked)
table = {f"@{i}": q.Window(str(i), "w", "x", str(i)) for i in range(1, 9)}
work, todo, ranks = Q.lines(table, [talk(1, "your_turn", 900, True), talk(2, "your_turn", 60), talk(3, "asking", 30), talk(4, "your_turn", 9000, asked=False),
                             talk(5, "background", 10), talk(6, "working", 10), talk(6, "your_turn", 99, True), talk(2, "your_turn", 500, True),
                             talk(7, "your_turn", 9999, True)], NOW)
got = [clean(x).split(":")[0].strip() for x in todo], ranks, [clean(x).strip() for x in work], [i for i, x in enumerate(todo) if q.c(q.DIM, "\u25cf") in x]
if got != (["\u25cf 1", "\u25cf 2", "? 3", "\u25cf 7"], [3, 1, 0, 2], ["5 6"], [0, 3]):
    bad.append(("对话顺序", str(got), 0))

# 看没看过:十分钟内按过键的客户端,眼前的窗口才算在看;窗口名里有 | 也不错位
import types
att = Q(None)
att.sock = "x"
now = int(time.time())
real = q.subprocess.run
q.subprocess.run = lambda *a, **k: types.SimpleNamespace(stdout="P|@1|$0|1|%1||||||s||a|b\nP|@2|$0|2|%2|\u2726\u00b2|x:1 y:2||||||s|c\n".replace("||||||s||a|b", "||||||||s|a|b")
                                                         .replace("y:2||||||s", "y:2||||||s") + f"C|@1|{now - 30}\nC|@2|{now - 700}\n")
table, subs, looking = att.windows()
q.subprocess.run = real
if looking != {"@1"} or table["@1"].name != "a|b" or subs != {"%2": "\u00b2"}:
    bad.append(("看没看过", str((table, subs, looking)), 0))

# 溢出:账号名和套餐从 0 到 40 个字,限额 0 到 6 条,账号 1 到 8 个;名字至少要剩 1 个字,不能整个消失
for n, left, right in itertools.product((0, 1, 4, 5, 8, 13, 14, 15, 40), ("x", "长"), ("", "Plus", "Standard", "Enterprise", "企业版超长套餐名")):
    for stale, limits in itertools.product((0, 86000), range(7)):
        row = [q.Account("a", (left * n + " " + right).strip(), q.CLAUDE, NOW - stale,
                [q.Limit("x", "57FAG3"[i], 100, NOW + 6 * 86400, 7 * 86400, True, True) for i in range(limits)])]
        blocks = q.quota_blocks(q.load_conf(), row * 8, NOW)
        if len(blocks) != 8 or any(len(b) != 1 + 2 * limits for b in blocks) or n and clean(blocks[0][0])[0] not in left + right:
            bad.append((f"账号 {n}{left} {right}", clean(blocks[0][0]), len(blocks[0])))
        for line in blocks[0]:
            check(f"账号名 {n} 字 {right} 限额 {limits}", line)

m = q.Machine()
for v in (0, 9, 99, 100):
    for t in (None, -5, 0, 99, 100, 127):
        m.cpu = m.memory = m.disk = m.io_wait = lambda v=v: v
        m.temperature = lambda t=t: t
        m.read()
        for line in m.lines(conf):
            check(f"机器 {v}% {t}°", line)
for ms in (False, 1, 999, 1000, 9999, 10000, 99999, 10**7):
    for link in (None, True, False):
        m.link = link
        for name in ("BJ", "GGL", "CF"):
            m.net, m.history = {name: ms}, {name: [1]}
            check(f"延迟 {ms}", m.net_line(name, 600, 1000))

# 上面用自己的算法量宽度;再让 tmux 实际排一遍,以它的光标位置为准
sock = f"sidebarlimit{os.getpid()}"
lines = [v for k, v in seen.items() if k.strip()]
picked = [x for x in lines if re.search(r"100|999|[一-龥]{3}|前|没|断|\.\ds|\u0301|°|[?!\u25cf]", clean(x[1]))][:120] + random.sample(lines, 30)
with tempfile.TemporaryDirectory() as d:
    with open(f"{d}/p.py", "w") as f:
        f.write("import sys,termios,tty,re\ntty.setraw(0)\nout=[]\n"
                "for l in open(sys.argv[1],encoding='utf-8').read().split('\\n'):\n"
                " sys.stdout.write('\\r\\x1b[K'+l+'\\x1b[6n');sys.stdout.flush();b=''\n"
                " while not b.endswith('R'): b+=sys.stdin.read(1)\n"
                " out.append(re.search(r';(\\d+)R',b).group(1))\n"
                "open(sys.argv[2],'w').write(' '.join(out))\n")
    with open(f"{d}/lines", "w", encoding="utf-8") as f:
        f.write("\n".join(line for _, line in picked))
    env = {k: v for k, v in os.environ.items() if k != "TMUX"}
    env["LC_ALL"] = "C.UTF-8"
    subprocess.run(["tmux", "-u", "-L", sock, "-f", "/dev/null", "new-session", "-d", "-x", "60", "-y", "5",
                    f"python3 {d}/p.py {d}/lines {d}/out"], env=env, check=True)
    for _ in range(100):
        if os.path.exists(f"{d}/out") and os.path.getsize(f"{d}/out"):
            break
        time.sleep(0.1)
    time.sleep(0.2)
    columns = open(f"{d}/out").read().split()
    subprocess.run(["tmux", "-L", sock, "kill-server"], env=env, capture_output=True)
    path = f"/tmp/tmux-{os.getuid()}/{sock}"
    if os.path.exists(path):
        os.unlink(path)
assert len(columns) == len(picked)
for (what, line), col in zip(picked, columns):
    if int(col) - 1 != W:
        bad.append((what + "(tmux 实测)", clean(line), int(col) - 1))

if "--show" in sys.argv:
    for k in seen:
        print(f"|{k}|")
for b in bad[:20]:
    print("BAD", b)
print(f"{len(cases)} 组,{len(seen)} 种不同的行,tmux 实测 {len(picked)} 行")
print("OK" if not bad else f"{len(bad)} BAD")
