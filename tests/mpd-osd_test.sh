#!/usr/bin/env bash
# mpd.sh OSD Lyrics 开关测试 (source + mock, 无 MPD/rofi/D-Bus)
# 运行: bash tests/mpd-osd_test.sh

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

# ---- 隔离 HOME/XDG ----
export HOME="$TEST_DIR/home"
export XDG_CONFIG_HOME="$TEST_DIR/config"
export XDG_CACHE_HOME="$TEST_DIR/cache"
export XDG_RUNTIME_DIR="$TEST_DIR/run"
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR"

# ---- mock ROFI_DIR 结构 ----
MOCK_ROFI="$TEST_DIR/rofi"
mkdir -p "$MOCK_ROFI/scripts" "$MOCK_ROFI/applets/type-5" "$MOCK_ROFI/images"
cp "$SCRIPT" "$MOCK_ROFI/scripts/mpd.sh"

cat >"$MOCK_ROFI/scripts/util.sh" <<'EOF'
icon() { echo ""; }
EOF

cat >"$MOCK_ROFI/scripts/lib-module.sh" <<'EOF'
module_parse() { :; }
module_loop() { :; }
module_sub_rofi() {
    cat >/dev/null
    printf '%s\n' "${MOCK_SUB_CHOICE:-}"
}
EOF

cat >"$MOCK_ROFI/applets/type-5/style-2.rasi" <<'EOF'
* { USE_ICON = NO; }
EOF

FAKE_BIN="$TEST_DIR/bin"
mkdir -p "$FAKE_BIN"
export BUSCTL_LOG="$TEST_DIR/busctl.log"
export SET_LOG="$TEST_DIR/set.log"
export SETSID_LOG="$TEST_DIR/setsid.log"
export NOTIFY_LOG="$TEST_DIR/notify.log"
export EVENT_LOG="$TEST_DIR/event.log"
export STATUS_COUNT="$TEST_DIR/status.count"
export PKILL_LOG="$TEST_DIR/pkill.log"
export MOCK_OSD_STOPPED="$TEST_DIR/osd-stopped"

# mpc: 固定状态; %file% 为空 → 不触发封面拉取
cat >"$FAKE_BIN/mpc" <<'EOF'
#!/usr/bin/env bash
case "$*" in
"status %state%") echo playing ;;
"status %repeat%") echo on ;;
"status %random%") echo off ;;
"status %single%") echo off ;;
"-f %title% current") echo "Title" ;;
"-f %artist% current") echo "Artist" ;;
"-f %file% current") echo "" ;;
"status %currenttime%/%totaltime%") echo "1:00/3:00" ;;
*) exit 0 ;;
esac
EOF

# 进程存在性由测试变量驱动; pkill 后置 stopped 标记, 避免 _osd_stop 真的等 3s
cat >"$FAKE_BIN/pgrep" <<'EOF'
#!/usr/bin/env bash
[[ "${1:-}" == "-x" && "${2:-}" == "osdlyrics" ]] || exit 1
[[ "${MOCK_OSD_RUNNING:-0}" == "1" && ! -f "${MOCK_OSD_STOPPED:-/nonexistent}" ]]
EOF

# 禁止测试调用真实 pkill (不能碰用户正在跑的 osdlyrics)
cat >"$FAKE_BIN/pkill" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${PKILL_LOG:-/dev/null}"
case "$*" in
*-x\ osdlyrics* | *-9\ -x\ osdlyrics*) : >"${MOCK_OSD_STOPPED:-/dev/null}" ;;
esac
exit 0
EOF

# xdg-dbus-proxy 只用于 command -v 检查; supervisor 由 setsid mock 截住
printf '#!/usr/bin/env bash\nexit 0\n' >"$FAKE_BIN/xdg-dbus-proxy"
# Mpris2 代理脚本桩 (被测脚本只检查存在性; 真正执行在 setsid supervisor 里, 测试不跑)
MPRIS2_STUB="$TEST_DIR/mpris2.py"
: >"$MPRIS2_STUB"

# D-Bus Config 服务: GetBool 返回 MOCK_OSD_STATE; status 按次数模拟 Daemon 就绪
cat >"$FAKE_BIN/busctl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$BUSCTL_LOG"
if [[ "$*" == *" status "* ]]; then
    if [[ "$*" == *"org.osdlyrics.Daemon"* && -f "${MOCK_OSD_STOPPED:-/nonexistent}" ]]; then
        exit 1
    fi
    if [[ "$*" == *"PlayerProxy.Mpris2"* ]]; then
        [[ "${MOCK_MPRIS2_OWNED:-0}" == "1" ]]
        exit
    fi
    printf 'status\n' >>"$EVENT_LOG"
    n=$(cat "$STATUS_COUNT" 2>/dev/null || echo 0)
    n=$((n + 1))
    printf '%s\n' "$n" >"$STATUS_COUNT"
    [[ "$n" -ge "${MOCK_DAEMON_READY_AFTER:-1}" ]]
    exit
fi
case "$*" in
*" GetBool "*)
    case "${!#}" in
    General/display-mode-scroll) printf 'b %s\n' "${MOCK_SCROLL_STATE:-false}" ;;
    *) printf 'b %s\n' "${MOCK_OSD_STATE:-true}" ;;
    esac
    ;;
*" SetBool "*)
    printf '%s\n' "$*" >>"$SET_LOG"
    printf 'set %s\n' "${!#}" >>"$EVENT_LOG"
    [[ "${MOCK_BUSCTL_FAIL:-0}" == "1" ]] && exit 1
    ;;
*" GetCurrentPlayer"*)
    printf 'ba{sv} true 5 "name" s "%s" "appname" s "" "binname" s "" "cmd" s "" "icon" s "%s"\n' \
        "${MOCK_CURRENT_PLAYER:-mpd}" "${MOCK_CURRENT_PLAYER:-mpd}"
    ;;
esac
exit 0
EOF

cat >"$FAKE_BIN/setsid" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$SETSID_LOG"
printf 'setsid %s\n' "$*" >>"$EVENT_LOG"
exit 0
EOF

printf '#!/usr/bin/env bash\nexit 0\n' >"$FAKE_BIN/osdlyrics"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>"$NOTIFY_LOG"\n' >"$FAKE_BIN/notify-send"
printf '#!/usr/bin/env bash\nexit 0\n' >"$FAKE_BIN/systemctl"
printf '#!/usr/bin/env bash\nexit 0\n' >"$FAKE_BIN/mpdris2-rs"
chmod +x "$FAKE_BIN"/*

export PATH="$FAKE_BIN:$PATH"
source_mpd() {
    # shellcheck disable=SC1090
    source "$MOCK_ROFI/scripts/mpd.sh" 2>/dev/null
    OSD_MPRIS2_SCRIPT="$MPRIS2_STUB"
}
source_mpd

# ---- 1. 状态读取 ----
export MOCK_OSD_RUNNING=1 MOCK_OSD_STATE=true
assert_cond "状态: 运行中且 OSD 开 → _osd_on 返回 0" "_osd_on"

export MOCK_OSD_STATE=false
assert_cond "状态: 运行中且 OSD 关 → _osd_on 返回非 0" "! _osd_on"

# 未运行时不触碰 Config 服务 (避免自动激活 ini_config daemon)
export MOCK_OSD_RUNNING=0
: >"$BUSCTL_LOG"
_osd_on || true
assert_cond "状态: 进程未运行 → 不调用 busctl" "! grep -q 'GetBool' \"\$BUSCTL_LOG\""

# ---- 2. 菜单高亮 ----
export MOCK_OSD_RUNNING=1 MOCK_OSD_STATE=true MOCK_SCROLL_STATE=false
source_mpd
assert_cond "菜单: OSD 开 → active 含索引 6" "[[ \",\$MODULE_ACTIVE,\" == *',6,'* ]]"
assert_cond "菜单: OSD 开 → urgent 不含索引 6" "[[ \",\$MODULE_URGENT,\" != *',6,'* ]]"

export MOCK_OSD_STATE=false MOCK_SCROLL_STATE=false
source_mpd
assert_cond "菜单: 两种歌词都关 → active 不含索引 6" "[[ \",\$MODULE_ACTIVE,\" != *',6,'* ]]"
assert_cond "菜单: 两种歌词都关 → 不高亮 (普通态)" "[[ \",\$MODULE_URGENT,\" != *',6,'* ]]"

export MOCK_OSD_STATE=false MOCK_SCROLL_STATE=true
source_mpd
assert_cond "菜单: Desktop 开 → active 含索引 6" "[[ \",\$MODULE_ACTIVE,\" == *',6,'* ]]"

# ---- 3. handler: 运行中翻转 ----
export MOCK_OSD_RUNNING=1 MOCK_OSD_STATE=true
: >"$SET_LOG"
handle_osd_lyrics
assert_cond "handler: OSD 开 → SetBool false" "grep -q 'SetBool sb General/display-mode-osd false' \"\$SET_LOG\""

export MOCK_OSD_STATE=false
: >"$SET_LOG"
handle_osd_lyrics
assert_cond "handler: OSD 关 → SetBool true" "grep -q 'SetBool sb General/display-mode-osd true' \"\$SET_LOG\""

# ---- 3b. 桌面滚动歌词: 同一套 toggle 走另一个 key ----
export MOCK_OSD_RUNNING=1 MOCK_OSD_STATE=false MOCK_SCROLL_STATE=false
: >"$SET_LOG"
_lyric_toggle scroll
assert_cond "scroll: 关 → SetBool true" "grep -q 'SetBool sb General/display-mode-scroll true' \"\$SET_LOG\""
export MOCK_SCROLL_STATE=true
: >"$SET_LOG"
_lyric_toggle scroll
assert_cond "scroll: 开 → SetBool false" "grep -q 'SetBool sb General/display-mode-scroll false' \"\$SET_LOG\""

# ---- 3c. Lyrics 子菜单派发 ----
export MOCK_SCROLL_STATE=false
export MOCK_SUB_CHOICE=' 󰯂 Desktop Lyrics   off'
: >"$SET_LOG"
handle_lyrics
assert_cond "submenu: 选 Desktop → SetBool scroll true" "grep -q 'SetBool sb General/display-mode-scroll true' \"\$SET_LOG\""

# ---- 4. handler: 未运行 → 先拉起, 等 Daemon 就绪后再开 OSD ----
export MOCK_OSD_RUNNING=0 MOCK_OSD_STATE=false MOCK_DAEMON_READY_AFTER=3
: >"$SET_LOG"
: >"$SETSID_LOG"
: >"$EVENT_LOG"
: >"$STATUS_COUNT"
handle_osd_lyrics
assert_cond "handler: 未运行 → 先拉起 osdlyrics" "head -1 \"\$EVENT_LOG\" | grep -q '^setsid'"
assert_cond "handler: 等待 Daemon 3 次探测" "[[ \"\$(cat \"\$STATUS_COUNT\")\" == 3 ]]"
assert_cond "handler: Daemon 就绪后 SetBool true" "grep -q '^set true\$' \"\$EVENT_LOG\""
assert_cond "handler: SetBool 在启动之后" \
    "[[ \"\$(head -1 \"\$EVENT_LOG\")\" == setsid* ]] && [[ \"\$(tail -1 \"\$EVENT_LOG\")\" == 'set true' ]]"
export MOCK_DAEMON_READY_AFTER=1

# ---- 4b. 过滤 Mpris2 代理: 启动时只让 daemon 看到 mpd ----
reset_osd() {
    rm -f "$XDG_RUNTIME_DIR/dwm"/*.sock "$MOCK_OSD_STOPPED"
    : >"$SET_LOG" : >"$SETSID_LOG" : >"$EVENT_LOG"
    : >"$STATUS_COUNT" : >"$BUSCTL_LOG" : >"$PKILL_LOG"
}
reset_osd
export MOCK_OSD_RUNNING=0 MOCK_OSD_STATE=false MOCK_DAEMON_READY_AFTER=1
handle_osd_lyrics
assert_cond "filtered: supervisor 拉起 xdg-dbus-proxy" "grep -q 'xdg-dbus-proxy' \"\$SETSID_LOG\""
assert_cond "filtered: supervisor 拉起 Mpris2 代理" "grep -qF \"\$MPRIS2_STUB\" \"\$SETSID_LOG\""
assert_cond "filtered: supervisor 拉起 osdlyrics" "grep -q 'osdlyrics' \"\$SETSID_LOG\""
assert_cond "filtered: SetBool true" "grep -q 'SetBool sb General/display-mode-osd true' \"\$SET_LOG\""

# ---- 4c. 运行中但当前是 firefox → 重启到过滤代理 ----
reset_osd
export MOCK_OSD_RUNNING=1 MOCK_OSD_STATE=false MOCK_CURRENT_PLAYER=firefox MOCK_DAEMON_READY_AFTER=1
handle_osd_lyrics
assert_cond "firefox: 先 pkill 旧实例" "grep -q -- '-x osdlyrics' \"\$PKILL_LOG\""
assert_cond "firefox: pkill 代理带 python3 前缀 (不误杀 supervisor)" "grep -q -- '-f /usr/bin/python3 ' \"\$PKILL_LOG\""
assert_cond "firefox: 重启到过滤代理" "grep -q 'xdg-dbus-proxy' \"\$SETSID_LOG\""
assert_cond "firefox: 新实例 Mpris2 代理" "grep -qF \"\$MPRIS2_STUB\" \"\$SETSID_LOG\""

# ---- 4d. 已经是 mpd → 只翻转, 不重启 ----
reset_osd
export MOCK_OSD_RUNNING=1 MOCK_OSD_STATE=false MOCK_CURRENT_PLAYER=mpd
handle_osd_lyrics
assert_cond "mpd: 不 pkill" "! grep -q -- '-x osdlyrics' \"\$PKILL_LOG\""
assert_cond "mpd: 直接 SetBool true" "grep -q 'SetBool sb General/display-mode-osd true' \"\$SET_LOG\""
assert_cond "mpd: 不重启代理" "! grep -q 'xdg-dbus-proxy' \"\$SETSID_LOG\""

# ---- 4f. Desktop 冷启动同样先启动再写 ----
reset_osd
export MOCK_OSD_RUNNING=0 MOCK_SCROLL_STATE=false MOCK_DAEMON_READY_AFTER=1
_lyric_toggle scroll
assert_cond "scroll cold: 先拉起 osdlyrics" "grep -q 'osdlyrics' \"\$SETSID_LOG\""
assert_cond "scroll cold: SetBool scroll true" "grep -q 'SetBool sb General/display-mode-scroll true' \"\$SET_LOG\""

# ---- 4g. Desktop 也受 Firefox 抢占影响 → 重启到过滤代理 ----
reset_osd
export MOCK_OSD_RUNNING=1 MOCK_SCROLL_STATE=false MOCK_CURRENT_PLAYER=firefox MOCK_DAEMON_READY_AFTER=1
_lyric_toggle scroll
assert_cond "scroll firefox: pkill 旧实例" "grep -q -- '-x osdlyrics' \"\$PKILL_LOG\""
assert_cond "scroll firefox: 重启过滤代理" "grep -q 'xdg-dbus-proxy' \"\$SETSID_LOG\""

# ---- 4e. 过滤代理不可用 → 回退普通启动 ----
reset_osd
export MOCK_OSD_RUNNING=0 MOCK_OSD_STATE=false MOCK_DAEMON_READY_AFTER=1
OSD_MPRIS2_SCRIPT="$TEST_DIR/missing-mpris2.py"
handle_osd_lyrics
assert_cond "fallback: 缺 Mpris2 脚本 → 普通启动" "! grep -q 'xdg-dbus-proxy' \"\$SETSID_LOG\" && grep -q 'osdlyrics' \"\$SETSID_LOG\""
OSD_MPRIS2_SCRIPT="$MPRIS2_STUB"

export MOCK_CURRENT_PLAYER=mpd

# ---- 5. 失败路径 ----
rm -f "$MOCK_OSD_STOPPED" "$XDG_RUNTIME_DIR/dwm"/*.sock
: >"$STATUS_COUNT"
export MOCK_OSD_RUNNING=1 MOCK_OSD_STATE=true MOCK_BUSCTL_FAIL=1
: >"$NOTIFY_LOG"
handle_osd_lyrics
assert_cond "失败: SetBool 失败 → 通知" "grep -q 'Failed to toggle' \"\$NOTIFY_LOG\""

export MOCK_BUSCTL_FAIL=0
export MOCK_OSD_RUNNING=0
# 临时遮蔽 command -v osdlyrics, 模拟未安装 (PATH 里仍有真实 osdlyrics)
command() {
    [[ "$1" == "-v" && "$2" == "osdlyrics" ]] && return 1
    builtin command "$@"
}
: >"$NOTIFY_LOG"
handle_osd_lyrics
unset -f command
assert_cond "失败: 未安装 osdlyrics → 通知" "grep -q 'osdlyrics not found' \"\$NOTIFY_LOG\""

echo
if [[ "$FAIL" == "0" ]]; then
    echo "ALL PASS"
else
    echo "SOME FAILED"
    exit 1
fi
