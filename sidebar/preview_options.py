#!/usr/bin/env python3
"""额度侧栏的几种样子，并排显示，供挑选。只画图，不读任何真实数据。

用法：python3 sidebar/preview_options.py
每种样子 11 格宽，不超过 39 行；超了直接报错。
额度和今日 token 是 2026-12-24 19 点前后（北京时间）的真实数；CPU 等机器数是示意，D 是假想的出错情形。
"""

import re
import unicodedata

W, H = 11, 39
RESET = "\033[0m"
TEXT, MUTED, DIM = "#cdd6f4", "#7f849c", "#585b70"
GREEN, YELLOW, RED = "#a6c98b", "#e4b35e", "#df8896"  # 与底部状态栏同色
CLAUDE, CODEX, AGY = "#fab387", "#89b4fa", "#a6e3a1"
UP, DOWN, CACHE = "\U000f005d", "\U000f0045", "\U000f0450"


def c(color, text):
    h = color.lstrip("#")
    r, g, b = (int(h[i:i + 2], 16) for i in (0, 2, 4))
    return f"\033[38;2;{r};{g};{b}m{text}{RESET}"


def width(text):
    plain = re.sub(r"\033\[[0-9;]*m", "", text)
    return sum(2 if unicodedata.east_asian_width(ch) in "WF" else 1 for ch in plain)


def ends(left, right):
    """左右两头对齐，正好 11 格。"""
    return left + " " * (W - width(left) - width(right)) + right


def used_color(p):
    return RED if p >= 80 else YELLOW if p >= 50 else GREEN


def pred_color(p):
    return RED if p >= 120 else YELLOW if p >= 100 else DIM


def pie(p):
    return "\U000f0130" if p <= 1 else chr(0xF0A9E + max(0, min(7, round(p / 12.5) - 1)))


def track(used, passed, color):
    tick = round(passed / 100 * (W - 1))
    return "".join(
        c(TEXT, "∣") if i == tick
        else c(color, "•") if (i + 0.5) / W * 100 <= used
        else c("#45475a", "·")
        for i in range(W))


def quota(p, reset, color, old=False):
    if p is None:
        return ends(c(DIM, "\U000f0130") + c(DIM, "  --"), c(DIM, reset))
    return ends(c(DIM if old else color, pie(p)) + c(DIM if old else used_color(p), f"{p:3d}%"), c(DIM, reset))


SEP = c("#45475a", "─" * W)
# 名字 套餐 颜色 5h% 5h重置 7d% 7d重置 7d已过% 预计% 今日(输入+写缓存 输出 读缓存)
ACCOUNTS = [
    ("Claude", "20x", CLAUDE, 31, "19:00", 85, "周日", 67, 163, ("70.4M", "10.5M", "1.32B")),
    ("Moshui", "Plus", CODEX, 25, "20:26", 15, "周四", 10, 248, None),
    ("WZP", "Team", CODEX, 0, "23:54", 31, "周日", 65, 48, ("0", "0", "0")),
    ("AGY", "Gm", AGY, 41, "22:36", 30, "周一", 42, 188, None),
]


def machine(bj="415ms", ai=" 10ms", bj_color=GREEN, ai_color=GREEN):
    return [
        ends(c(CODEX, "\uf4bc") + c(TEXT, " 12%"), c("#cba6f7", "\uefc5") + c(TEXT, " 38%")),
        ends(c("#f9e2af", "\U000f02ca") + c(TEXT, " 68%"), c(CLAUDE, "\U000f050f") + c(TEXT, " 46°")),
        ends(c(MUTED, "北京"), c(bj_color, bj)),
        ends(c(MUTED, "国际"), c(ai_color, ai)),
        SEP,
    ]


def tok(accounts_index, part):
    t = ACCOUNTS[accounts_index][9]
    return t[part] if t else TOKENS[accounts_index][part]


TOKENS = {1: ("968K", "142K", "15.0M"), 3: ("222K", "289K", "1.2M")}


def option_a():
    out = machine()
    for i, (name, tier, col, p5, r5, p7, r7, el, pred, _) in enumerate(ACCOUNTS):
        out += [
            ends(c(col, name), c(MUTED, tier)),
            quota(p5, r5, col),
            quota(p7, r7, col),
            ends(c(MUTED, "预计"), c(pred_color(pred), f"{pred}%")),
            "",
        ]
    return out[:-1] + [SEP, ends(c(DIM, "额度"), c(DIM, "2m前")), "   " + c(DIM, "18:54")]


def option_b():
    out = []
    for name, tier, col, p5, r5, p7, r7, el, pred, _ in ACCOUNTS:
        out += [
            ends(c(col, name), c(MUTED, tier)),
            quota(p5, r5, col),
            quota(p7, r7, col),
            ends(c(MUTED, "预计"), c(pred_color(pred), f"{pred}%")),
            "",
        ]
    return out[:-1] + [SEP, ends(c(DIM, "额度"), c(DIM, "2m前"))]


def option_c():
    out = machine()
    for i, (name, tier, col, p5, r5, p7, r7, el, pred, _) in enumerate(ACCOUNTS):
        out += [
            ends(c(col, name), c(MUTED, tier)),
            quota(p5, r5, col),
            quota(p7, r7, col),
            track(p7, el, col),
            ends(c(MUTED, "预计"), c(pred_color(pred), f"{pred}%")),
            ends(c(DIM, UP), c(MUTED, tok(i, 0))),
            ends(c(DIM, DOWN), c(TEXT, tok(i, 1))),
            ends(c(DIM, CACHE), c(MUTED, tok(i, 2))),
        ]
    return out + [SEP, "   " + c(DIM, "18:54")]


def option_d():
    return machine("断", "1.4s", RED, YELLOW) + [
        ends(c(DIM, "Claude"), c(YELLOW, "47m前")),   # 过期：数字留着变灰，写明多旧
        quota(31, "19:00", CLAUDE, old=True),
        quota(85, "周日", CLAUDE, old=True),
        ends(c(MUTED, "预计"), c(DIM, "163%")),
        "",
        ends(c(CODEX, "Moshui"), c(MUTED, "Plus")),    # 重置时刻缺失
        quota(25, "--", CODEX),
        quota(15, "周四", CODEX),
        ends(c(MUTED, "预计"), c(DIM, "--")),
        "",
        ends(c(CODEX, "WZP"), c(MUTED, "Team")),       # 已过重置时刻，旧百分比作废
        quota(None, "已重置", CODEX),
        quota(31, "周日", CODEX),
        ends(c(MUTED, "预计"), c(DIM, "48%")),
        "",
        ends(c(DIM, "AGY"), c(RED, "没数据")),          # 超过 24 小时或没有文件
        "", "", "", "",
        SEP, ends(c(DIM, "额度"), c(YELLOW, "47m前")), "   " + c(DIM, "19:41"),
    ]


def main():
    options = [("A 建议", option_a()), ("B 只看额度", option_b()),
               ("C 全放", option_c()), ("D 出错时(A)", option_d())]
    for name, lines in options:
        assert len(lines) <= H, f"{name}: {len(lines)} 行，超过 {H}"
        for line in lines:
            assert width(line) <= W, f"{name}: 超宽 {width(line)} 格 {line}"
    gap = "    "
    print("\n  " + gap.join(n + " " * (W + 2 - width(n)) for n, _ in options))
    print("  " + gap.join(f"{len(l)} 行".ljust(W + 1) for _, l in options))
    border = c("#45475a", "│")
    for i in range(H):
        row = []
        for _, lines in options:
            line = lines[i] if i < len(lines) else ""
            row.append(border + line + " " * (W - width(line)) + border)
        print("  " + gap.join(row))
    print()


if __name__ == "__main__":
    main()
