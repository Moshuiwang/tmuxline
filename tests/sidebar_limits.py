#!/usr/bin/env python3
"""额度侧栏排版的极限测试:把会变长的地方全取极端值,再放进真的 tmux 里量一遍宽度。
用法:sidebar_limits.py <quota-sidebar-collect.py> [--show]"""
import io, importlib.util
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
        for line in block + block.flat:
            check(f"已用 {used} 剩 {left} 旧 {age} 名字 {name}", line)

# 对话名字也取极端值
Q = q.Attention
for name, index, mark, shells in itertools.product(["ops", "很长的中文窗口名字", "x" * 50, "🇹🇿旗", "锦书👀", "💁-R1", "", "a|b"], ["3", "12", "123", "Mb", "M"], ["", "\u00b9", "\u2079\u207a"], (0, 3, 12)):
    for state, old in (("asking", 0), ("approval", 99999), ("your_turn", 10**7), ("your_turn", 700), ("working", 0), ("working", 99999), ("background", 500)):
        table = {"@1": q.Window(index, name, "s", 1)}
        todo, small = Q.lines(table, [q.Talk("claude", "s", "@1", "%1", state, NOW - old, False, 0, mark, "", "", shells=shells)], NOW)
        todo = [line for _, line in todo]
        if len(small) != 1 or q.width(small[0][1]) > W:
            bad.append((f"精简对话 {index}", str(small), len(small)))
        if len(todo) != 1 or mark not in clean(todo[0]):
            bad.append((f"对话 {index}{name}{mark} {state}", str(todo), len(todo)))
        for line in todo:
            check(f"对话 {index}{name}{mark} {state}", line)

for name in NAMES + ["", "🇹🇿tz", "👀" * 9, "很长的会话名字啊啊"]:
    for up in ("", "1M", "23H", "100Y"):
        check(f"会话 {name} {up}", q.head_line(name, up))
for offset, want in ((0, "UTC"), (28800, "UTC+8"), (-18000, "UTC-5"), (50400, "UTC+14"), (19800, "+5:30"), (-12600, "-3:30"), (37800, "+10:30")):
    if q.zone_text(offset) != want:
        bad.append(("时区写法", q.zone_text(offset), want))

# 标尺:任何用量、任何时刻,14 格都是进度,没有别的字;Fable 的竖线写成 f
for used, here, mark in itertools.product(range(101), [None, *range(W)], "\u2223f"):
    reset = None if here is None else NOW + 7 * 86400 - (here * 7 * 86400 // W + 60)
    line = clean(q.track(q.Limit("7d", used, reset, 7 * 86400, True, True, False, mark), NOW, q.CLAUDE, False))
    full = sum((i + 0.5) * 100 / W <= used for i in range(W))
    if line != "".join(mark if i == here else "\u2022" if i < full else "\u00b7" for i in range(W)):
        bad.append((f"标尺 用{used} 竖线{here}", line, mark))

# 竖线的颜色:只有正好落在最后一个粗点上才跟粗点同色;旧数一律灰
for used, here, stale, want in ((50, 6, False, q.CLAUDE), (50, 5, False, q.TEXT), (50, 7, False, q.TEXT), (4, 0, False, q.CLAUDE), (0, 0, False, q.TEXT),
                                (100, 13, False, q.CLAUDE), (50, 6, True, q.MUTED)):
    line = q.track(q.Limit("7d", used, NOW + 7 * 86400 - (here * 7 * 86400 // W + 60), 7 * 86400, True, True), NOW, q.CLAUDE, stale)
    if q.c(want, "\u2223") not in line:
        bad.append((f"竖线颜色 用{used} 竖线{here} 旧{stale}", clean(line), want))

# 按窗口编号排;去留次序:卡住 → 没看过 → 看过 → 在干活 → 后台还在跑;一个窗口只写最要紧的;没提过问的不列;刚停下 5 秒内当还在干活
def talk(i, state, old, seen=False, asked=True):
    return q.Talk("claude", f"{i}-{old}", f"@{i}", f"%{i}", state, NOW - old, seen, 0, "", "", "", asked)
table = {f"@{i}": q.Window(str(i), "w", "x", str(i)) for i in range(1, 10)}
both = Q.lines(table, [talk(1, "your_turn", 900, True), talk(2, "your_turn", 60), talk(3, "asking", 30), talk(4, "your_turn", 9000, asked=False),
                              talk(5, "background", 10), talk(6, "working", 10), talk(6, "your_turn", 99, True), talk(2, "working", 500),
                              talk(7, "your_turn", 9999, True), talk(8, "your_turn", 2), talk(9, "unknown", 50)], NOW)
(blinks, todo), (sblinks, small) = (tuple(zip(*x)) for x in both)
got = [clean(x)[:3] for x in todo], [x[:2] for x in blinks], [next(k for k in ("RED", "YELLOW", "DIM", "BLUE") if x.replace("\033[1m", "").startswith(q.c(getattr(q, k), clean(x)[0]) + " " + q.c(getattr(q, k), "w"))) for x in todo], [x.count("\033[1m") for x in todo]
if got != ([chr(0xF0C9E + 2 * n) + " w" for n in (1, 2, 3, 5, 6, 7, 8)], ["-", "-", "-", "-", "2:", "-", "2:"],
           ["DIM", "YELLOW", "RED", "BLUE", "BLUE", "DIM", "BLUE"], [0, 2, 2, 0, 0, 0, 0]):
    bad.append(("对话顺序", str(got), 0))
# 精简成编号:一行 7 个,颜色照旧,在干活的给出闪在哪一格、亮暗各画什么;两位数直接写数字、放不下换行;别的会话用字母
icon = lambda n: chr(0xF0C9E + 2 * n)
if [clean(x) for x in small] != [" ".join(icon(n) for n in (1, 2, 3, 5, 6, 7, 8))] or not small[0].startswith(q.c(q.DIM, icon(1)) + " " + q.c(q.YELLOW, icon(2)) + " " + q.c(q.RED, icon(3))):
    bad.append(("精简编号", str(small), 0))
if clean(sblinks[0]).split(",") != [f"10:{icon(6)}:{chr(ord(icon(6)) + 1)}", f"14:{icon(8)}:{chr(ord(icon(8)) + 1)}"]:
    bad.append(("精简编号闪哪几格", sblinks[0], 0))
labels = [str(n) for n in range(1, 13)] + ["Ma", "Mm", "M"]
full, rows = Q.lines({f"@{x}": q.Window(x, "w", "x", x) for x in labels}, [talk(x, "working", 10) for x in labels], NOW)
if {clean(x).index("w") for _, x in full} != {3}:
    bad.append(("有两位数时名字要对齐", str([clean(x) for _, x in full]), 0))
if [clean(x) for _, x in rows] != [" ".join(map(icon, range(1, 8))), f"{icon(8)} {icon(9)} 10 11 12 \U000f0bec", "\U000f0c10 M"] or clean(rows[1][0]).split(",")[2] != "6:10:10" \
        or len(set(rows[1][0].split(",")[2].split(":")[1:])) != 2:
    bad.append(("精简编号:两位数和字母", str(rows), 0))

# 看没看过:十分钟内按过键的客户端,眼前的窗口才算在看;窗口名里有 | 也不错位
import types
def pane(window, index, pane_id, name, **more):
    row = dict.fromkeys(q.Pane._fields, "") | dict(window=window, session="$0", index=str(index), pane=pane_id, session_name="s", name=name) | more
    return "P|" + "|".join(row.values()) + "\n"
att = Q(None)
att.sock = "x"
now = int(time.time())
real = q.subprocess.run
q.subprocess.run = lambda *a, **k: types.SimpleNamespace(stdout=pane("@1", 1, "%1", "a|b") + pane("@2", 2, "%2", "c", sub_mark="\u2726\u00b2", subs="x:1 y:2") + f"C|@1|{now - 30}\nC|@2|{now - 700}\n")
table, subs, looking = att.windows()
q.subprocess.run = real
if looking != {"@1"} or table["@1"].name != "a|b" or subs != {"%2": "\u00b2"}:
    bad.append(("看没看过", str((table, subs, looking)), 0))

# 溢出:账号名和套餐从 0 到 40 个字,限额 0 到 6 条,账号 1 到 8 个;名字至少要剩 1 个字,不能整个消失
for n, left, right in itertools.product((0, 1, 4, 5, 8, 13, 14, 15, 40), ("x", "长"), ("", "Plus", "Standard", "Enterprise", "企业版超长套餐名")):
    for stale, limits in itertools.product((0, 86000), range(7)):
        row = [q.Account("a", (left * n + " " + right).strip(), q.CLAUDE, NOW - stale,
                [q.Limit("x", 100, NOW + 6 * 86400, 7 * 86400, True, True) for i in range(limits)])]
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
        for second in ("", "/x"):
            for busy in (None, v):
                m.second_disk = lambda path, r=(busy, v): r
                m.read(second)
                for line in m.lines(conf):
                    check(f"机器 {v}% {t}° 第二块 {second} {busy}", line)
                if ("°" in clean(m.lines(conf)[1])) != (not second and t is not None):
                    bad.append(("第二块硬盘和温度只显示一个", clean(m.lines(conf)[1]), 0))
real = q.Machine()
if real.second_disk("/") != (None, None) or real.second_disk("/nonexistent") != (None, None):
    bad.append(("第二块硬盘没挂上:不拿系统盘的数冒充", "", 0))
# 假的内核计数:10 秒里忙了 8 秒要读成 80%,换了一块盘要重新起算
clock, ticks, devs = [100.0], [5000], {"/": 1, "/x": 2049}
keep = q.os.stat, q.time.monotonic
q.os.stat = lambda p, *a, **k: type("S", (), {"st_dev": devs[p]}) if p in devs else keep[0](p, *a, **k)
q.time.monotonic = lambda: clock[0]
q.open = lambda *a, **k: io.StringIO("0 " * 9 + f"{ticks[0]} 0")
real.disk = lambda path="/": 20
got = [real.second_disk("/x")]
clock[0], ticks[0] = 110.0, 13000
got.append(real.second_disk("/x"))
devs["/x"] = 2050
got.append(real.second_disk("/x"))
del q.open
q.os.stat, q.time.monotonic = keep
if got != [(None, 20), (80, 20), (None, 20)]:
    bad.append(("第二块硬盘忙的占比", str(got), 0))
for ms in (False, 1, 999, 1000, 9999, 10000, 99999, 10**7):
    for link in (None, True, False):
        for name in ("BJ", "WWWW", "CF"):
            m.link = {name: link}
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
