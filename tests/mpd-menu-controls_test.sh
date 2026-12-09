#!/usr/bin/env bash
# mpd.sh Play Mode / Volume 测试 (source + mock, 无 MPD/rofi/yad)
# 运行: bash tests/mpd-menu-controls_test.sh

TEST_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$TEST_ROOT/rofi/scripts/mpd.sh"
TEST_DIR=$(mktemp -d)
trap 'rm -rf "$TEST_DIR"' EXIT

FAIL=0
assert_cond() { # msg cond
    if eval "$2"; then
        echo "ok: $1"
    else
        echo "FAIL: $1"
        FAIL=1
    fi
}
assert_eq() { # msg got want
    if [[ "$2" == "$3" ]]; then
        echo "ok: $1"
    else
        echo "FAIL: $1 (want [$3], got [$2])"
        FAIL=1
    fi
}

# ---- 隔离 HOME/XDG ----
export HOME="$TEST_DIR/home"
export XDG_CONFIG_HOME="$TEST_DIR/config"
export XDG_CACHE_HOME="$TEST_DIR/cache"
export XDG_RUNTIME_DIR="$TEST_DIR/run"
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR"

# ---- mock ROFI_DIR 结构 ----
MOCK_ROFI="$TEST_DIR/rofi"
mkdir -p "$MOCK_ROFI/scripts" "$MOCK_ROFI/applets/type-2" "$MOCK_ROFI/images"
cp "$SCRIPT" "$MOCK_ROFI/scripts/mpd.sh"

cat >"$MOCK_ROFI/scripts/util.sh" <<'EOF'
icon() { :; }
EOF

cat >"$MOCK_ROFI/scripts/lib-module.sh" <<'EOF'
module_parse() {
    : >"${REG_LOG:-/dev/null}"
    while IFS='|' read -r k i l s; do
        [[ -z "$k" ]] && continue
        printf '%s|%s|%s|%s\n' "$k" "$i" "$l" "$s" >>"${REG_LOG:-/dev/null}"
    done
}
module_loop() { :; }
module_sub_rofi() {
    printf '%s\n' "${MODULE_THEME:-}" >>"${SUB_THEME_LOG:-/dev/null}"
    printf '%s\n' "${MODULE_WIDTH:-}" >>"${SUB_WIDTH_LOG:-/dev/null}"
    cat >"${SUB_INPUT_LOG:-/dev/null}"
    printf '%s\n' "${MOCK_SUB_CHOICE:-}"
}
EOF

cat >"$MOCK_ROFI/applets/type-2/style-3.rasi" <<'EOF'
* { USE_ICON = YES; }
EOF

FAKE_BIN="$TEST_DIR/bin"
mkdir -p "$FAKE_BIN"
export REG_LOG="$TEST_DIR/registry.log"
export SUB_INPUT_LOG="$TEST_DIR/submenu-stdin.log"
export SUB_THEME_LOG="$TEST_DIR/submenu-theme.log"
export SUB_WIDTH_LOG="$TEST_DIR/submenu-width.log"
export MPC_LOG="$TEST_DIR/mpc.log"
export NOTIFY_LOG="$TEST_DIR/notify.log"
export YAD_LOG="$TEST_DIR/yad.log"
export SYSTEMCTL_LOG="$TEST_DIR/systemctl.log"
export SET_LOG="$TEST_DIR/set.log"

# mpc: 读状态按 MOCK_* 返回; 其余命令写 MPC_LOG
cat >"$FAKE_BIN/mpc" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "status" ]]; then
    case "${2:-}" in
    %state%) echo "${MOCK_STATE:-playing}" ;;
    %repeat%) echo "${MOCK_REPEAT:-off}" ;;
    %random%) echo "${MOCK_RANDOM:-off}" ;;
    %single%) echo "${MOCK_SINGLE:-off}" ;;
    %volume%) echo "${MOCK_VOLUME:- 75%}" ;;
    *) echo "1:00/3:00  ｜  75%" ;;
    esac
    exit 0
fi
if [[ "${1:-}" == "-f" ]]; then
    exit 0
fi
printf '%s\n' "$*" >>"${MPC_LOG:-/dev/null}"
exit 0
EOF

# yad: 输出预设值后按 MOCK_YAD_STATUS 退出
cat >"$FAKE_BIN/yad" <<'EOF'
#!/usr/bin/env bash
printf 'yad\n' >>"${YAD_LOG:-/dev/null}"
printf '%s\n' "${MOCK_YAD_VALUES:-}"
exit "${MOCK_YAD_STATUS:-0}"
EOF

printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>"${NOTIFY_LOG:-/dev/null}"\n' >"$FAKE_BIN/notify-send"
cat >"$FAKE_BIN/busctl" <<'EOF'
#!/usr/bin/env bash
case "$*" in
*" GetBool "*)
    case "${!#}" in
    General/display-mode-scroll) printf 'b %s\n' "${MOCK_SCROLL_STATE:-false}" ;;
    *) printf 'b %s\n' "${MOCK_OSD_STATE:-false}" ;;
    esac
    ;;
*" SetBool "*) printf '%s\n' "$*" >>"${SET_LOG:-/dev/null}" ;;
esac
exit 0
EOF
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>"${SYSTEMCTL_LOG:-/dev/null}"\nexit 0\n' >"$FAKE_BIN/systemctl"
printf '#!/usr/bin/env bash\nexit 0\n' >"$FAKE_BIN/mpdris2-rs"
printf '#!/usr/bin/env bash\nexit 0\n' >"$FAKE_BIN/osdlyrics"
printf '#!/usr/bin/env bash\nexit 0\n' >"$FAKE_BIN/setsid"
printf '#!/usr/bin/env bash\nexit 0\n' >"$FAKE_BIN/xdg-dbus-proxy"
cat >"$FAKE_BIN/pgrep" <<'EOF'
#!/usr/bin/env bash
[[ "${1:-}" == "-x" && "${2:-}" == "osdlyrics" ]] || exit 1
[[ "${MOCK_OSD_RUNNING:-0}" == "1" ]]
EOF
printf '#!/usr/bin/env bash\nexit 0\n' >"$FAKE_BIN/pkill"
chmod +x "$FAKE_BIN"/*

export PATH="$FAKE_BIN:$PATH"

source_mpd() {
    # shellcheck disable=SC1090
    source "$MOCK_ROFI/scripts/mpd.sh" 2>/dev/null
    OSD_MPRIS2_SCRIPT="$TEST_DIR/mpris2.py"
}
: >"$TEST_DIR/mpris2.py"

source_mpd

# ---- 1. 播放模式判定 (纯函数) ----
assert_eq "state: repeat off → order" "$(_play_mode_from_flags off on on)" "order"
assert_eq "state: repeat on + single off + random off → list" "$(_play_mode_from_flags on off off)" "list"
assert_eq "state: repeat on + random on → random" "$(_play_mode_from_flags on on off)" "random"
assert_eq "state: repeat on + single on → single" "$(_play_mode_from_flags on off on)" "single"
assert_eq "state: repeat on + single once → single" "$(_play_mode_from_flags on off once)" "single"

export MOCK_REPEAT=on MOCK_RANDOM=on MOCK_SINGLE=off
source_mpd
assert_eq "state: 从 mpc 读取 → random" "$(_play_mode_state)" "random"
assert_eq "icon: random" "$(_play_mode_icon random)" $'\uf074'
assert_eq "icon: list" "$(_play_mode_icon list)" $'\uf0b6'
assert_eq "icon: order" "$(_play_mode_icon order)" '󰐑'
assert_eq "icon: single" "$(_play_mode_icon single)" '󰬺'

# ---- 2. 播放模式切换序列 ----
run_set_mode() { : >"$MPC_LOG"; _set_play_mode "$1"; }
run_set_mode order
assert_eq "set: order 序列" "$(cat "$MPC_LOG")" $'-q single off\n-q random off\n-q repeat off'
run_set_mode list
assert_eq "set: list 序列" "$(cat "$MPC_LOG")" $'-q single off\n-q random off\n-q repeat on'
run_set_mode random
assert_eq "set: random 序列" "$(cat "$MPC_LOG")" $'-q single off\n-q random on\n-q repeat on'
run_set_mode single
assert_eq "set: single 序列" "$(cat "$MPC_LOG")" $'-q random off\n-q single on\n-q repeat on'
assert_cond "set: repeat 永远最后写" '[[ "$(tail -1 "$MPC_LOG")" == *repeat* ]]'

# ---- 3. 子菜单: 当前项打勾 + 选择派发 ----
export MOCK_REPEAT=on MOCK_RANDOM=off MOCK_SINGLE=off
export MOCK_SUB_CHOICE='    Shuffle'
: >"$MPC_LOG" : >"$SUB_INPUT_LOG" : >"$SUB_THEME_LOG" : >"$SUB_WIDTH_LOG"
handle_play_mode
assert_cond "submenu: Play Mode 使用 type-1/style-2" "grep -q 'applets/type-1/style-2.rasi' \"\$SUB_THEME_LOG\""
assert_cond "submenu: Play Mode 宽度 400" "grep -qx '400' \"\$SUB_WIDTH_LOG\""
assert_cond "submenu: 当前 list → ✓ Repeat all" "grep -q '✓ .*Repeat all' \"\$SUB_INPUT_LOG\""
assert_cond "submenu: 非当前项不打扰" "! grep -q '✓ .*Shuffle' \"\$SUB_INPUT_LOG\""
assert_eq "submenu: 选 Shuffle → random 序列" "$(cat "$MPC_LOG")" $'-q single off\n-q random on\n-q repeat on'

export MOCK_SUB_CHOICE=''
: >"$MPC_LOG"
handle_play_mode
assert_cond "submenu: ESC 不写 MPD" "[[ ! -s \"\$MPC_LOG\" ]]"

# ---- 4. 音量解析 / 图标 ----
assert_eq "volume: ' 75%' → 75" "$(_volume_percent ' 75%')" "75"
assert_eq "volume: '0%' → 0" "$(_volume_percent '0%')" "0"
assert_eq "volume: '-1%' → -1" "$(_volume_percent '-1%')" "-1"
assert_eq "volume: 'n/a' → -1" "$(_volume_percent 'n/a')" "-1"
assert_eq "volume icon: 0" "$(_volume_level 0)" '󰖁'
assert_eq "volume icon: 10" "$(_volume_level 10)" '󰕿'
assert_eq "volume icon: 50" "$(_volume_level 50)" '󰖀'
assert_eq "volume icon: 90" "$(_volume_level 90)" '󰕾'

# ---- 5. 音量滑块: 实时写 + OK 保留 ----
export MOCK_VOLUME=' 75%' MOCK_YAD_VALUES=$'70\n60' MOCK_YAD_STATUS=0
: >"$MPC_LOG" : >"$NOTIFY_LOG" : >"$YAD_LOG"
handle_volume
assert_eq "volume: 逐值实时写" "$(cat "$MPC_LOG")" $'-q volume 70\n-q volume 60'
assert_cond "volume: OK 不回滚" "! grep -q 'volume 75' \"\$MPC_LOG\""
assert_cond "volume: 拉起 yad" "grep -q '^yad$' \"\$YAD_LOG\""

# ---- 6. 音量滑块: ESC 回滚原值 ----
export MOCK_YAD_STATUS=1
: >"$MPC_LOG"
handle_volume
assert_eq "volume: ESC 回滚 75" "$(cat "$MPC_LOG")" $'-q volume 70\n-q volume 60\n-q volume 75'

# ---- 7. 无音量控制 ----
export MOCK_VOLUME='-1%' MOCK_YAD_STATUS=0
: >"$MPC_LOG" : >"$NOTIFY_LOG" : >"$YAD_LOG"
handle_volume
assert_cond "volume: -1% → 提示不可用" "grep -q 'volume control is not available' \"\$NOTIFY_LOG\""
assert_cond "volume: 不可用时不拉起 yad" "[[ ! -s \"\$YAD_LOG\" ]]"
assert_cond "volume: 不可用时不写 MPD" "[[ ! -s \"\$MPC_LOG\" ]]"

# ---- 7b. 缺 yad ----
export MOCK_VOLUME=' 75%'
command() {
    [[ "$1" == "-v" && "$2" == "yad" ]] && return 1
    builtin command "$@"
}
: >"$NOTIFY_LOG" : >"$YAD_LOG" : >"$MPC_LOG"
handle_volume
unset -f command
assert_cond "volume: 缺 yad → 提示" "grep -q 'yad not found' \"\$NOTIFY_LOG\""
assert_cond "volume: 缺 yad 不拉起 yad" "[[ ! -s \"\$YAD_LOG\" ]]"
assert_cond "volume: 缺 yad 不写 MPD" "[[ ! -s \"\$MPC_LOG\" ]]"

# ---- 8. 注册表: 7 个入口 / 图标随状态 ----
export MOCK_REPEAT=on MOCK_RANDOM=on MOCK_SINGLE=off MOCK_VOLUME=' 50%' MOCK_OSD_RUNNING=0
source_mpd
assert_eq "registry: 7 个入口" "$(wc -l <"$REG_LOG")" "7"
assert_cond "registry: play-mode 图标 = random" "grep -q '^play-mode|'\"\$(_play_mode_icon random)\"'|' \"\$REG_LOG\""
assert_cond "registry: volume 图标 = medium" "grep -q '^volume|󰖀|' \"\$REG_LOG\""
assert_cond "registry: lyrics 入口存在" "grep -q '^lyrics|󰨖|' \"\$REG_LOG\""
assert_cond "registry: 旧 repeat/random/single 已移除" "! grep -qE '^(repeat|random|single|osd-lyrics)\|' \"\$REG_LOG\""

# ---- 8b. Lyrics 子菜单主题 ----
export MOCK_OSD_RUNNING=0 MOCK_SUB_CHOICE=''
: >"$SUB_THEME_LOG" : >"$SUB_WIDTH_LOG"
handle_lyrics
assert_cond "submenu: Lyrics 使用 type-1/style-2" "grep -q 'applets/type-1/style-2.rasi' \"\$SUB_THEME_LOG\""
assert_cond "submenu: Lyrics 宽度 400" "grep -qx '400' \"\$SUB_WIDTH_LOG\""

# ---- 9. 歌词高亮: 任一模式开启 → index 6 ----
export MOCK_OSD_RUNNING=1 MOCK_OSD_STATE=false MOCK_SCROLL_STATE=true
source_mpd
assert_cond "menu: scroll 开 → active 含 6" "[[ \",\$MODULE_ACTIVE,\" == *',6,'* ]]"
export MOCK_SCROLL_STATE=false
source_mpd
assert_cond "menu: 两种歌词都关 → active 不含 6" "[[ \",\$MODULE_ACTIVE,\" != *',6,'* ]]"

echo
if ((FAIL)); then
    echo "FAILED"
    exit 1
fi
echo "ALL PASS"
