"""待定单(要产品负责人定的事):读 trace-kit 写的 asks.json,对上活着的会话,算侧栏的角标。只读,从不改文件。
字段以 trace-kit 的接口约定为准;里面的文字是别处写来的,只当数据:这里统一去掉控制字符和 tmux 格式符。
后台(quota-sidebar-collect.py)和浮窗(quota-sidebar-popup.py)共用。"""

import json
import os
import re

CLASSES = ("wait", "due", "unclear")   # 也是排序次序
SOURCES = ("session", "issue", "recheck")
ASK_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9_-]{0,31}")   # 开头不能是 -:编号会当参数传给 tk-ask
SESSION_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9-]{0,63}")
MAX_BYTES = 2 * 1024 * 1024
SUPER = "⁰¹²³⁴⁵⁶⁷⁸⁹"
MANY = "⁺"   # 10 条以上:还是一格


def path():
    state = os.environ.get("TK_STATE_DIR") or os.path.join(os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state"), "trace-kit")
    return os.path.join(state, "asks.json")


def text(value, limit=400):
    """别处写来的一段字:换行当空格,去掉控制字符,去掉 tmux 会展开的 #{ #[ #( 开头的 #。"""
    if not isinstance(value, str):
        return ""
    value = "".join(ch for ch in " ".join(value[:4 * limit].split()) if ch.isprintable())
    return re.sub(r"#+(?=[\[{(])", "", value)[:limit]


def moment(value):
    return int(value) if isinstance(value, (int, float)) and not isinstance(value, bool) and 0 < value < 1e11 else None


def item(raw):
    """一条待定单整理成固定的样子;编号、类别、来源、提问时刻不对的返回 None。"""
    if not isinstance(raw, dict):
        return None
    ask_id, asked = raw.get("id"), moment(raw.get("asked_at"))
    if not (isinstance(ask_id, str) and ASK_ID.fullmatch(ask_id) and asked
            and raw.get("class") in CLASSES and raw.get("source") in SOURCES):
        return None
    sid, url, cwd = raw.get("session_id"), raw.get("url"), raw.get("cwd")
    return {"id": ask_id, "kind": "ask", "class": raw["class"], "source": raw["source"],
            "label": text(raw.get("label"), 60), "question": text(raw.get("question")),
            "suggest": text(raw.get("suggest")), "if_silent": text(raw.get("if_silent")),
            "asked_at": asked, "due_at": moment(raw.get("due_at")),
            "session_id": sid if isinstance(sid, str) and SESSION_ID.fullmatch(sid) else None,
            "url": url if isinstance(url, str) and re.fullmatch(r"https?://[!-~]{1,500}", url) and not re.search(r"#[\[{(]", url) else None,
            # 目录要原样拿去用,不能改字;带控制字符的不认
            "cwd": cwd if isinstance(cwd, str) and cwd.startswith("/") and cwd.isprintable() else None}


def load(file=None):
    """(待定单, 出错说明)。文件不存在 = 空、没出错;读不懂的要说出来,不能当成没有。"""
    try:
        with open(file or path(), "rb") as f:
            raw = f.read(MAX_BYTES + 1)
    except FileNotFoundError:
        return [], None
    except OSError:
        return [], "待定单读不出"
    try:
        data = json.loads(raw.decode("utf-8")) if len(raw) <= MAX_BYTES else None
        if data["schema"] != 1 or not isinstance(data["items"], list):
            return [], "待定单读不出"
    except (ValueError, KeyError, TypeError, RecursionError):
        return [], "待定单读不出"
    items = [item(x) for x in data["items"]]
    return [x for x in items if x], "待定单有坏条目" if None in items else None


def collect(items, talks, table, panes):
    """待定单加上正在弹窗提问、等批准的会话,对上现在的窗口,按 类别、提问时刻 排。
    window_id 有值 = 会话还开着(Claude 看会话记录,Codex 看钩子记的会话号);talks、table、panes 是后台扫出来的。"""
    live = {}
    for x in panes.values():
        if x.codex and x.codex_id and x.window in table:
            live[x.codex_id] = x.window, x.pane
    live.update({x.id: (x.window, x.pane) for x in talks if x.agent == "claude"})
    out = [dict(x) for x in items]
    for x in talks:
        if x.agent == "claude" and x.state in ("asking", "approval"):
            out.append({"id": "", "kind": x.state, "class": "wait", "source": "session",
                        "label": text(table[x.window].name, 60), "suggest": "", "if_silent": "一直等",
                        "question": "在弹窗里问你" if x.state == "asking" else "等你批准操作或计划",
                        "asked_at": int(x.since), "due_at": None, "session_id": x.id, "url": None, "cwd": None,
                        "window_id": x.window, "pane_id": x.pane})   # 弹窗就在它自己的分屏:同一会话号开了两份也不串
    for x in out:
        if x["kind"] == "ask":
            x["window_id"], x["pane_id"] = live.get(x["session_id"], (None, None))
        x["window"] = table[x["window_id"]].label if x["window_id"] else None
    return sorted(out, key=lambda x: (CLASSES.index(x["class"]), x["asked_at"], x["id"]))


def in_window(entry):
    """角标记在窗口编号后面;否则记在「会话」标题旁。只看会话还开不开着,不看来源:会话已关、或没有会话号的记在标题旁。"""
    return bool(entry["window_id"])


def badge(entries):
    """(一格的字, 是不是只有没说清的)。没有就是 None。数字只数明确要定的,没说清的不算。"""
    if not entries:
        return None
    firm = sum(x["class"] != "unclear" for x in entries)
    if not firm:
        return "?", True
    return (SUPER[firm] if firm < 10 else MANY), False


def badges(entries):
    """({窗口: (字, 只有没说清的, 最早从什么时候)}, 标题旁的 (字, 只有没说清的) 或 None)。"""
    windows, rest = {}, []
    for x in entries:
        if in_window(x):
            windows.setdefault(x["window_id"], []).append(x)
        else:
            rest.append(x)
    return {w: (*badge(v), min(x["asked_at"] for x in v)) for w, v in windows.items()}, badge(rest)
