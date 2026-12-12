#!/usr/bin/env bash
# 窄屏用的额度紧凑段：C=Claude 7 天已用% A=AGY 3p 周已用%(缺省取 Argon)或 F=Fable 已用%,两者取较高的 X=codex 7 天已用%（数据文件同 tmux-claude-usage.sh）
a=$HOME/.claude/tmux-claude-usage-api.dat; b=$HOME/.claude/tmux-claude-usage.dat
c=$HOME/.local/state/tmux-codex-quota/tmux-codex-usage.dat
g=$HOME/.local/state/tmux-agy-quota/tmux-agy-usage.dat
now=$(date +%s); c7=; f=; x=; ag=
if [ -r "$a" ] && read -r t _ _ d7 _ fb _ < "$a" && [ $((now - t)) -lt 1800 ]; then c7=$d7; f=$fb
elif [ -r "$b" ] && read -r t _ _ d7 _ < "$b" && [ $((now - t)) -lt 86400 ]; then c7=$d7; fi
[ -r "$c" ] && read -r ct _ _ cx _ < "$c" && [ $((now - ct)) -lt 86400 ] && x=$cx
if [ -r "$g" ] && read -r gt _ _ gp3 _ gar _ < "$g" && [ $((now - gt)) -lt 86400 ]; then
  # 0% 不显示:3p 为 0 / 缺省时取 Argon,也为 0 就不出 A 段
  if [[ $gp3 =~ ^[0-9]+$ ]] && [ "$gp3" -gt 0 ]; then ag=$gp3
  elif [[ $gar =~ ^[0-9]+$ ]] && [ "$gar" -gt 0 ]; then ag=$gar; fi
fi
seg=""
[ -n "$c7" ] && seg+=" C${c7}"
f=${f%%.*}; [[ $f =~ ^[0-9]+$ ]] || f=
if [ -n "$ag" ] && [ "$ag" -ge "${f:-0}" ]; then seg+=" A${ag}"
elif [ -n "$f" ]; then seg+=" F${f}"; fi
[ -n "$x" ] && [ "$x" != "-" ] && seg+=" X${x}"
if [ "${1:-}" = plain ]; then [ -n "$seg" ] && printf '%s' "${seg# }"; else [ -n "$seg" ] && printf '#[bg=#313244]#[fg=#cdd6f4]%s #[default]' "$seg"; fi
