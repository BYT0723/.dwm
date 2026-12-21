#!/usr/bin/env bash
# colorscheme 新 schema (color0..15 + background/foreground/cursor/reverse_cursor):
#   set_dwm_theme 原样输出 palette.<key>; get_bg_fg_colors/dunst 用 background/foreground;
#   dwm-status-tools loader 把 color0..7 映射为 black..white shell 变量.
# 运行: bash tests/colorscheme_test.sh
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$REPO/tools/theme.sh"

fail=0
check() { # desc cond
    if eval "$2"; then
        echo "PASS: $1"
    else
        echo "FAIL: $1"
        fail=1
    fi
}

T_HOME=$(mktemp -d)
trap 'rm -rf "$T_HOME"' EXIT
export HOME="$T_HOME"
mkdir -p "$HOME/.config/dwm/colorschemes" "$HOME/.config/dunst" "$HOME/.local/state/dwm"
T_BIN="$T_HOME/bin"
mkdir -p "$T_BIN"
for cmd in pgrep pkill gsettings dunstctl; do
    printf '#!/usr/bin/env bash\nexit 0\n' >"$T_BIN/$cmd"
    chmod +x "$T_BIN/$cmd"
done
cat >"$T_BIN/xrdb" <<'EOF'
#!/usr/bin/env bash
cat <<'X'
palette.color0: #b4b5b9
palette.color1: #f52a65
palette.color2: #587539
palette.color3: #8c6c3e
palette.color4: #2e7de9
palette.color5: #9854f1
palette.color6: #007197
palette.color7: #6172b0
palette.color8: #a1a6c5
palette.color15: #3760bf
palette.background: #e1e2e7
palette.foreground: #3760bf
palette.cursor: #3760bf
palette.reverse_cursor: #e1e2e7
X
EOF
chmod +x "$T_BIN/xrdb"
export PATH="$T_BIN:$PATH"

cat >"$HOME/.config/dwm/theme.json" <<'EOF'
{"light":{"colorscheme":"test","icon":"TestIcon"}}
EOF
cat >"$HOME/.config/dwm/colorschemes/test.json" <<'EOF'
{
  "color0": "#000000",
  "color1": "#010101",
  "color15": "#151515",
  "background": "#e1e2e7",
  "foreground": "#3760bf",
  "cursor": "#3760bf",
  "reverse_cursor": "#e1e2e7"
}
EOF

source "$SCRIPT"
system-notify() { :; }
info-notify() { :; }
tool-notify() { :; }

# ---------- set_dwm_theme ----------
printf 'dwm.col_black: #111111\ndwm.col_color0: #222222\npalette.stale: #333333\n' >"$HOME/.Xresources"
set_dwm_theme light
check "Xresources 写新键 color0" 'grep -qx "palette.color0: #000000" "$HOME/.Xresources"'
check "Xresources 写新键 color15" 'grep -qx "palette.color15: #151515" "$HOME/.Xresources"'
check "Xresources 写 background" 'grep -qx "palette.background: #e1e2e7" "$HOME/.Xresources"'
check "Xresources 写 foreground" 'grep -qx "palette.foreground: #3760bf" "$HOME/.Xresources"'
check "Xresources 写 cursor" 'grep -qx "palette.cursor: #3760bf" "$HOME/.Xresources"'
check "Xresources 写 reverse_cursor" 'grep -qx "palette.reverse_cursor: #e1e2e7" "$HOME/.Xresources"'
check "Xresources 清掉旧 dwm.col_* 行" '! grep -q "^dwm\.col_" "$HOME/.Xresources"'
check "Xresources 清掉旧 palette 键" '! grep -q "^palette\.stale:" "$HOME/.Xresources"'

# ---------- get_bg_fg_colors ----------
check "bg/fg 取 background/foreground" '[ "$(get_bg_fg_colors)" = "#e1e2e7 #3760bf" ]'

# ---------- set_dunst_theme ----------
cat >"$HOME/.config/dunst/dunstrc" <<'EOF'
[global]
background = "#000000"
foreground = "#ffffff"
frame_color = "#000000"
icon_theme = "OldIcon"
EOF
set_dunst_theme light
check "dunst background = background" 'grep -qx "background = \"#e1e2e7\"" "$HOME/.config/dunst/dunstrc"'
check "dunst foreground = foreground" 'grep -qx "foreground = \"#3760bf\"" "$HOME/.config/dunst/dunstrc"'
check "dunst frame_color = foreground" 'grep -qx "frame_color = \"#3760bf\"" "$HOME/.config/dunst/dunstrc"'
check "dunst icon_theme" 'grep -qx "icon_theme = \"TestIcon\"" "$HOME/.config/dunst/dunstrc"'

# ---------- dwm-status-tools loader ----------
out=$(bash -c 'source "$1/dwm-status-tools.sh" >/dev/null 2>&1; printf "%s|%s|%s|%s|%s|%s|%s|%s" "$black" "$red" "$green" "$yellow" "$blue" "$magenta" "$cyan" "$white"' _ "$REPO")
check "status color0..7 映射为 black..white" \
    '[ "$out" = "#b4b5b9|#f52a65|#587539|#8c6c3e|#2e7de9|#9854f1|#007197|#6172b0" ]'

echo
if [ "$fail" = 0 ]; then echo "ALL PASS"; else echo "FAILED"; exit 1; fi
