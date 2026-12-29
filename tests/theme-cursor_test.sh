#!/usr/bin/env bash
# theme.sh cursor 按 mode 配置回归测试 (get_cursor_config + set_dwm_theme/set_gtk_theme):
# 运行: bash tests/theme-cursor_test.sh
SCRIPT="$(dirname "$(dirname "$(readlink -f "$0")")")/tools/theme.sh"

fail=0
check() { # desc cond
    if eval "$2"; then
        echo "PASS: $1"
    else
        echo "FAIL: $1"
        fail=1
    fi
}

# ---------- 隔离 HOME (THEME_CONF 在 source 时绑定, 必须先 export) ----------
REAL_HOME="$HOME"
T_HOME=$(mktemp -d)
export HOME="$T_HOME"
mkdir -p "$HOME/.config/dwm" "$HOME/.local/state/dwm"
T_BIN="$T_HOME/bin"
mkdir -p "$T_BIN"
GSETTINGS_LOG="$T_HOME/gsettings.log"
printf '#!/usr/bin/env bash\necho "$@" >>"%s"\nexit 0\n' "$GSETTINGS_LOG" >"$T_BIN/gsettings"
chmod +x "$T_BIN/gsettings"
printf '#!/usr/bin/env bash\nexit 0\n' >"$T_BIN/pgrep"
chmod +x "$T_BIN/pgrep"
printf '#!/usr/bin/env bash\nexit 0\n' >"$T_BIN/pkill"
chmod +x "$T_BIN/pkill"
DUMP_COUNT="$T_HOME/dump.count"
export DUMP_COUNT
export DUMP_DELAY_CALLS=0
cat >"$T_BIN/dump_xsettings" <<'EOF'
#!/usr/bin/env bash
n=0
[ -f "$DUMP_COUNT" ] && n=$(cat "$DUMP_COUNT")
n=$((n + 1))
echo "$n" >"$DUMP_COUNT"
if [ "$n" -le "${DUMP_DELAY_CALLS:-0}" ]; then
    printf '%s\n' 'Net/ThemeName "Old"' 'Net/IconThemeName "Old-Icon"'
else
    grep -E '^Net/(ThemeName|IconThemeName) ' "$HOME/.xsettingsd" 2>/dev/null
fi
EOF
chmod +x "$T_BIN/dump_xsettings"
export PATH="$T_BIN:$PATH"
# grep/sed/jq/xrdb 用系统真实命令；pgrep/pkill/gsettings 已 mock

source "$SCRIPT"
system-notify() { :; } # 去 dunst 依赖
info-notify() { :; }
tool-notify() { :; }

write_conf() { printf '%s' "$1" >"$HOME/.config/dwm/theme.json"; }
reset_out() {
    rm -f "$HOME/.Xresources" "$HOME/.xsettingsd"
    rm -f "$HOME/.gtkrc-2.0" "$HOME/.config/gtk-3.0/settings.ini" "$HOME/.config/gtk-4.0/settings.ini"
    rm -f "$HOME/.local/state/dwm/current-theme" "$GSETTINGS_LOG"
    touch "$HOME/.Xresources"
}

# ---------- 场景 1: 旧顶层 cursor 不再读取 ----------
write_conf '{"cursor":{"theme":"G-Theme","size":28},"light":{"gtk":"T","icon":"I"},"dark":{"gtk":"T","icon":"I"}}'
check "s1 light theme 忽略全局" '[ -z "$(get_cursor_config light theme)" ]'
check "s1 light size 忽略全局" '[ -z "$(get_cursor_config light size)" ]'
check "s1 dark theme 忽略全局" '[ -z "$(get_cursor_config dark theme)" ]'
reset_out
set_dwm_theme light
check "s1 Xresources 无全局光标" '! grep -q "Xcursor" "$HOME/.Xresources"'
set_gtk_theme light
check "s1 gtk3 无全局光标" '! grep -q "cursor" "$HOME/.config/gtk-3.0/settings.ini"'
check "s1 xsettingsd 无全局光标" '! grep -q "Cursor" "$HOME/.xsettingsd"'
check "s1 gsettings 无全局光标" '! grep -q "cursor" "$GSETTINGS_LOG"'

# ---------- 场景 2: light/dark 各自配置独立生效 ----------
write_conf '{"light":{"gtk":"T","icon":"I","cursor":{"theme":"L-Theme","size":20}},"dark":{"gtk":"T","icon":"I","cursor":{"theme":"D-Theme","size":30}}}'
check "s2 light theme 取 light" '[ "$(get_cursor_config light theme)" = "L-Theme" ]'
check "s2 light size 取 light" '[ "$(get_cursor_config light size)" = "20" ]'
check "s2 dark theme 取 dark" '[ "$(get_cursor_config dark theme)" = "D-Theme" ]'
check "s2 dark size 取 dark" '[ "$(get_cursor_config dark size)" = "30" ]'
reset_out
set_dwm_theme light
check "s2 Xresources theme=light" 'grep -qx "Xcursor.theme: L-Theme" "$HOME/.Xresources"'
check "s2 Xresources size=light" 'grep -qx "Xcursor.size: 20" "$HOME/.Xresources"'
set_gtk_theme light
check "s2 gtk3 theme=light" 'grep -qx "gtk-cursor-theme-name=L-Theme" "$HOME/.config/gtk-3.0/settings.ini"'
check "s2 gtk3 size=light" 'grep -qx "gtk-cursor-theme-size=20" "$HOME/.config/gtk-3.0/settings.ini"'
check "s2 gsettings theme=light" 'grep -qx "set org.gnome.desktop.interface cursor-theme L-Theme" "$GSETTINGS_LOG"'
check "s2 gsettings size=light" 'grep -qx "set org.gnome.desktop.interface cursor-size 20" "$GSETTINGS_LOG"'

# ---------- 场景 3: mode 缺字段不回退其他 mode/全局 ----------
write_conf '{"cursor":{"theme":"G-Theme","size":28},"light":{"gtk":"T","icon":"I"},"dark":{"gtk":"T","icon":"I","cursor":{"size":48}}}'
check "s3 dark theme 不回退全局" '[ -z "$(get_cursor_config dark theme)" ]'
check "s3 dark size 取 dark" '[ "$(get_cursor_config dark size)" = "48" ]'
check "s3 light theme 不回退全局" '[ -z "$(get_cursor_config light theme)" ]'
reset_out
set_dwm_theme dark
check "s3 Xresources 无全局 theme" '! grep -q "Xcursor.theme" "$HOME/.Xresources"'
check "s3 Xresources size=dark" 'grep -qx "Xcursor.size: 48" "$HOME/.Xresources"'
set_gtk_theme dark
check "s3 xsettingsd size=dark" 'grep -qx "Gtk/CursorThemeSize 48" "$HOME/.xsettingsd"'

# ---------- 场景 4: mode 全配 → 全取 mode ----------
write_conf '{"light":{"gtk":"T","icon":"I","cursor":{"theme":"L-Theme","size":20}},"dark":{"gtk":"T","icon":"I"}}'
check "s4 light theme 取 mode" '[ "$(get_cursor_config light theme)" = "L-Theme" ]'
check "s4 light size 取 mode" '[ "$(get_cursor_config light size)" = "20" ]'
reset_out
set_dwm_theme light
check "s4 Xresources theme=mode" 'grep -qx "Xcursor.theme: L-Theme" "$HOME/.Xresources"'
check "s4 Xresources size=mode" 'grep -qx "Xcursor.size: 20" "$HOME/.Xresources"'

# ---------- 场景 5: 全局+mode 全缺 → 不写光标行 ----------
write_conf '{"light":{"gtk":"T","icon":"I"},"dark":{"gtk":"T","icon":"I"}}'
check "s5 theme 为空" '[ -z "$(get_cursor_config light theme)" ]'
check "s5 size 为空" '[ -z "$(get_cursor_config light size)" ]'
reset_out
set_dwm_theme light
check "s5 Xresources 无光标行" '! grep -q "Xcursor" "$HOME/.Xresources"'
set_gtk_theme light
check "s5 gtk3 无光标行" '! grep -q "cursor" "$HOME/.config/gtk-3.0/settings.ini"'
check "s5 xsettingsd 无光标行" '! grep -q "Cursor" "$HOME/.xsettingsd"'

# ---------- 场景 6: 历史 `key = value` 格式/重复键 → 收敛为唯一行, 并同步 gsettings gtk-theme ----------
write_conf '{"light":{"gtk":"L-Theme","icon":"L-Icon"},"dark":{"gtk":"D-Theme","icon":"D-Icon"}}'
reset_out
printf '%s\n' \
    'gtk-theme-name = "Old-Theme"' \
    'gtk-icon-theme-name = "Old-Icon"' \
    'gtk-font-name = "Some Font 12"' \
    'gtk-theme-name = "Another-Old"' >"$HOME/.gtkrc-2.0"
set_gtk_theme light
check "s6 gtk2 theme 收敛为唯一新值" '[ "$(grep -c "^gtk-theme-name" "$HOME/.gtkrc-2.0")" = "1" ] && grep -qx "gtk-theme-name=\"L-Theme\"" "$HOME/.gtkrc-2.0"'
check "s6 gtk2 icon 收敛为唯一新值" '[ "$(grep -c "^gtk-icon-theme-name" "$HOME/.gtkrc-2.0")" = "1" ] && grep -qx "gtk-icon-theme-name=\"L-Icon\"" "$HOME/.gtkrc-2.0"'
check "s6 gtk2 无关键保留" 'grep -q "Some Font 12" "$HOME/.gtkrc-2.0"'
check "s6 gtk2 无旧值残留" '! grep -q "Old-Theme\|Another-Old\|Old-Icon" "$HOME/.gtkrc-2.0"'
check "s6 gsettings gtk-theme 同步" 'grep -qx "set org.gnome.desktop.interface gtk-theme L-Theme" "$GSETTINGS_LOG"'
set_gtk_theme light
check "s6 重复 apply 不累积" '[ "$(grep -c "^gtk-theme-name" "$HOME/.gtkrc-2.0")" = "1" ]'

# ---------- 场景 7: 等 xsettingsd 重载广播新值后才返回 ----------
write_conf '{"light":{"gtk":"L-Theme","icon":"L-Icon"},"dark":{"gtk":"D-Theme","icon":"D-Icon"}}'
reset_out
printf '%s\n' 'Net/ThemeName "Old"' 'Net/IconThemeName "Old-Icon"' >"$HOME/.xsettingsd"
DUMP_DELAY_CALLS=2
: >"$DUMP_COUNT"
set_gtk_theme light
DUMP_DELAY_CALLS=0
check "s7 轮询到 xsettingsd 广播新值后立即停止" '[ -s "$DUMP_COUNT" ] && [ "$(cat "$DUMP_COUNT")" = "3" ]'
check "s7 xsettingsd 值已更新" 'grep -qx "Net/IconThemeName \"L-Icon\"" "$HOME/.xsettingsd"'

rm -rf "$T_HOME"
export HOME="$REAL_HOME"
[ "$fail" -eq 0 ] && echo "ALL PASS" || echo "SOME FAIL"
exit "$fail"
