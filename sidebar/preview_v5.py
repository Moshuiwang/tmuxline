#!/usr/bin/env python3
"""11-column Ghostty/tmux live preview (v5):
- Top: Colored hardware icons (CPU/MEM/DSK/TMP, 100%-safe) + BJ/CF dual network probes
- Middle: 4 real aiusage accounts, unified provider color, short tick '∣',
          5h (HH:MM) & 7d (MM-DD) reset timestamps, per-account Today In/Out/Cache.
- Total content height: 42 lines (fits 44-row tmux pane cleanly).
"""

RESET = "\033[0m"
BOLD = "\033[1m"


def fg(hex_col: str) -> str:
    h = hex_col.lstrip("#")
    r, g, b = int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16)
    return f"\033[38;2;{r};{g};{b}m"


DIM = fg("#585b70")
MUTED = fg("#7f849c")
TEXT = fg("#cdd6f4")
SILVER = fg("#bac2de")
TRACK = fg("#2d3145")
SEP = f"{fg('#2a2e42')}{'─' * 11}{RESET}"
BORDER = f"{fg('#313244')}│{RESET}"

ACCOUNTS = [
    # (name, tier, p5, t5, r5, p7, t7, r7, col, in_s, out_s, cch_s)
    ("Zhipeng", "20x",  0.04, 0.35, "21:30", 0.88, 0.80, "12-20", "#fab387", "1.1M", "420K", "18.2M"),
    ("Moshui",  "Plus", 0.13, 0.45, "20:15", 0.51, 0.60, "12-23", "#89b4fa", "480K", "185K", " 3.2M"),
    ("WZP",     "Team", 0.00, 0.20, "22:00", 0.32, 0.55, "12-24", "#89b4fa", "110K", " 42K", " 820K"),
    ("Zhipeng", "AGY",  0.00, 0.10, "21:45", 0.38, 0.65, "12-21", "#a6e3a1", "230K", " 95K", " 1.4M"),
]


def pace_color(pct: float, time_frac: float) -> str:
    if pct >= 0.85:
        return "#f38ba8"
    if pct > time_frac:
        return "#f9e2af"
    return "#cdd6f4"


def pie_glyph(pct: float) -> str:
    if pct <= 0.01:
        return "\U000f0130"
    idx = max(0, min(7, round(pct * 8) - 1))
    return chr(0xF0A9E + idx)


def dot_track(pct: float, time_frac: float, col: str) -> str:
    """11-col hairline dot track with short centered vertical tick '∣'."""
    n = 11
    tick_pos = max(0, min(n - 1, round(time_frac * (n - 1))))
    out = []
    for pos in range(n):
        if pos == tick_pos:
            out.append(f"{fg('#e6edf3')}∣{RESET}")
        elif (pos + 0.5) / n <= pct:
            out.append(f"{fg(col)}•{RESET}")
        else:
            out.append(f"{TRACK}·{RESET}")
    return "".join(out)


def fmt_pct(pct: float) -> str:
    return f"{round(pct * 100):3d}%"


def main() -> None:
    lines = [
        f"{fg('#89b4fa')}\uf4bc{TEXT} 12% {fg('#cba6f7')}\uefc5{TEXT} 58%{RESET}",
        f"{fg('#f9e2af')}\U000f02ca{TEXT} 68% {fg('#fab387')}\U000f050f{TEXT} 46°{RESET}",
        f"{fg('#a6e3a1')}\U000f08be{RESET} {MUTED}BJ{RESET}   {SILVER} 28ms{RESET}",
        f"{fg('#a6e3a1')}\U000f08bd{RESET} {MUTED}CF{RESET}   {SILVER} 64ms{RESET}",
        SEP,
    ]

    for idx, (name, tier, p5, t5, r5, p7, t7, r7, col, in_s, out_s, cch_s) in enumerate(ACCOUNTS):
        gap = max(1, 11 - len(name) - len(tier))
        lines.append(f"{MUTED}{name}{' ' * gap}{SILVER}{tier}{RESET}")

        nc5 = pace_color(p5, t5)
        nc7 = pace_color(p7, t7)
        lines.append(
            f"{fg(col)}{pie_glyph(p5)}{RESET}{fg(nc5)}{fmt_pct(p5)}{RESET} "
            f"{fg(col)}{pie_glyph(p7)}{RESET}{BOLD}{fg(nc7)}{fmt_pct(p7)}{RESET}"
        )

        lines.append(dot_track(p5, t5, col))
        lines.append(dot_track(p7, t7, col))

        # Reset timestamps: left = 5h (HH:MM), right = 7d (MM-DD) -> 5 + 1 + 5 = 11 cols exact
        lines.append(f"{DIM}{r5} {r7}{RESET}")

        # Per-account Today In / Out / Cache
        lines.append(f"{DIM}\U000f005d{RESET}     {MUTED}{in_s:>5}{RESET}")
        lines.append(f"{DIM}\U000f0045{RESET}     {TEXT}{out_s:>5}{RESET}")
        lines.append(f"{DIM}\U000f0450{RESET}     {MUTED}{cch_s:>5}{RESET}")

        if idx < len(ACCOUNTS) - 1:
            lines.append(" " * 11)

    lines.extend([
        SEP,
        f"   {DIM}17:27{RESET}   ",
    ])

    top = f"{fg('#313244')}┌{'─' * 13}┐{RESET}"
    bot = f"{fg('#313244')}└{'─' * 13}┘{RESET}"
    print()
    print(f"  {top}")
    for line in lines:
        print(f"  {BORDER} {line} {BORDER}")
    print(f"  {bot}")
    print()


if __name__ == "__main__":
    main()
