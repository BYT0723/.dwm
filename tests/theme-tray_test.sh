#!/usr/bin/env bash
# theme.sh 托盘刷新回归测试:
#   restart_snixembed 仅当 PATH 中存在 snixembed 时才调 launch restart;
#   refresh_pasystray 通过 pactl 把默认 sink 原始音量 ±1 再原样恢复来触发
#   pasystray 的 GtkStatusIcon 重绘, 不重启进程 (无 systray 窗口抖动)。
# 运行: bash tests/theme-tray_test.sh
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

TMP=$(mktemp -d)
# 提取 restart_snixembed/refresh_pasystray (theme.sh 顶层有 dispatcher, 不能整体 source)
sed -n '/^restart_snixembed() {/,/^}$/p;/^refresh_pasystray() {/,/^}$/p' "$SCRIPT" >"$TMP/fn.sh"
if ! grep -q '^restart_snixembed() {' "$TMP/fn.sh"; then
    echo "FAIL: cannot extract restart_snixembed() from $SCRIPT"
    exit 1
fi
if ! grep -q '^refresh_pasystray() {' "$TMP/fn.sh"; then
    echo "FAIL: cannot extract refresh_pasystray() from $SCRIPT"
    fail=1
fi
source "$TMP/fn.sh"

LOG="$TMP/launch.log"
launch() { echo "$*" >>"$LOG"; } # 拦截, 不真启动
PASYTRAY_RUNNING=0
pgrep() { # 只模拟 pgrep -x pasystray; 其他查询交回真实 pgrep
    if [ "$1" = "-x" ] && [ "$2" = "pasystray" ]; then
        return "${PASYTRAY_RUNNING}"
    fi
    command pgrep "$@"
}

# ---------- snixembed ----------
# 场景 1: snixembed 存在
BIN="$TMP/bin"; mkdir -p "$BIN"
printf '#!/bin/sh\n' >"$BIN/snixembed"; chmod +x "$BIN/snixembed"
OLD_PATH="$PATH"; PATH="$BIN"
: >"$LOG"; restart_snixembed
PATH="$OLD_PATH"
check "snixembed 存在则 launch restart" 'grep -q "^restart snixembed snixembed$" "$LOG"'
check "仅 1 条调用" '[ "$(wc -l <"$LOG")" -eq 1 ]'

# 场景 2: snixembed 缺失
mkdir -p "$TMP/empty"
PATH="$TMP/empty"
: >"$LOG"; restart_snixembed
PATH="$OLD_PATH"
check "snixembed 缺失则零调用" '[ ! -s "$LOG" ]'
check "snixembed 恒返回 0" 'restart_snixembed >/dev/null 2>&1'

# ---------- pasystray (pactl 事件) ----------
PACTL_LOG="$TMP/pactl.log"
PACTL_SINK="sink0"
PACTL_VOL_LINE='front-left: 26341 / 40% / -23.75 dB, front-right: 26341 / 40% / -23.75 dB'
PACTL_GET_SINK_FAIL=0
PACTL_GET_VOL_FAIL=0
PACTL_SET_FAIL=0
pactl() {
    printf '%s\n' "$*" >>"$PACTL_LOG"
    case "$1" in
    get-default-sink)
        [ "$PACTL_GET_SINK_FAIL" = 1 ] && return 1
        [ -n "$PACTL_SINK" ] && printf '%s\n' "$PACTL_SINK"
        return 0
        ;;
    get-sink-volume)
        [ "$PACTL_GET_VOL_FAIL" = 1 ] && return 1
        printf 'Volume: %s\n' "$PACTL_VOL_LINE"
        return 0
        ;;
    set-sink-volume)
        [ "$PACTL_SET_FAIL" = 1 ] && return 1
        return 0
        ;;
    esac
    return 0
}

# 场景 3: 双声道相同音量 → +1 再原样恢复, 不重启进程
PACTL_VOL_LINE='front-left: 26341 / 40% / -23.75 dB, front-right: 26341 / 40% / -23.75 dB'
: >"$PACTL_LOG"; : >"$LOG"
refresh_pasystray
check "normal bump +1" 'grep -qx "set-sink-volume sink0 26342 26342" "$PACTL_LOG"'
check "normal restore exact" 'grep -qx "set-sink-volume sink0 26341 26341" "$PACTL_LOG"'
check "normal 恰 2 次 set" '[ "$(grep -c "^set-sink-volume" "$PACTL_LOG")" -eq 2 ]'
check "normal 不调用 launch" '[ ! -s "$LOG" ]'

# 场景 4: 满格 65536 → 向下 -1 再恢复
PACTL_VOL_LINE='front-left: 65536 / 100% / 0.00 dB'
: >"$PACTL_LOG"; : >"$LOG"
refresh_pasystray
check "max volume 向下 -1" 'grep -qx "set-sink-volume sink0 65535" "$PACTL_LOG"'
check "max volume 恢复 65536" 'grep -qx "set-sink-volume sink0 65536" "$PACTL_LOG"'
check "max volume 恰 2 次 set" '[ "$(grep -c "^set-sink-volume" "$PACTL_LOG")" -eq 2 ]'
check "max volume 不调用 launch" '[ ! -s "$LOG" ]'

# 场景 5: 左右声道不同 → 逐声道 ±1 且原样恢复
PACTL_VOL_LINE='front-left: 100 / 0% / -inf dB, front-right: 200 / 1% / -60 dB'
: >"$PACTL_LOG"; : >"$LOG"
refresh_pasystray
check "front-left bump +1" 'grep -qx "set-sink-volume sink0 101 201" "$PACTL_LOG"'
check "front-left restore" 'grep -qx "set-sink-volume sink0 100 200" "$PACTL_LOG"'
check "front-left 恰 2 次 set" '[ "$(grep -c "^set-sink-volume" "$PACTL_LOG")" -eq 2 ]'
check "front-left 不调用 launch" '[ ! -s "$LOG" ]'

# 场景 6: 无默认 sink / 读取失败 / 解析空 → 零 set, 恒返回 0
PACTL_SINK=""
: >"$PACTL_LOG"; : >"$LOG"
check "无默认 sink 返回 0" 'refresh_pasystray >/dev/null 2>&1'
check "无默认 sink 零 set" '! grep -q "^set-sink-volume" "$PACTL_LOG"'
check "无默认 sink 不调用 launch" '[ ! -s "$LOG" ]'

PACTL_SINK="sink0"; PACTL_GET_SINK_FAIL=1
: >"$PACTL_LOG"
check "get-default-sink 失败返回 0" 'refresh_pasystray >/dev/null 2>&1'
check "get-default-sink 失败零 set" '! grep -q "^set-sink-volume" "$PACTL_LOG"'
PACTL_GET_SINK_FAIL=0

PACTL_VOL_LINE=""
: >"$PACTL_LOG"
check "音量解析空返回 0" 'refresh_pasystray >/dev/null 2>&1'
check "音量解析空零 set" '! grep -q "^set-sink-volume" "$PACTL_LOG"'

# 场景 6b: pasystray 未运行 → 不触碰 pactl
PACTL_VOL_LINE='front-left: 26341 / 40% / -23.75 dB, front-right: 26341 / 40% / -23.75 dB'
PASYTRAY_RUNNING=1
: >"$PACTL_LOG"; : >"$LOG"
check "pasystray 未运行返回 0" 'refresh_pasystray >/dev/null 2>&1'
check "pasystray 未运行零 pactl 调用" '[ ! -s "$PACTL_LOG" ]'
check "pasystray 未运行不调用 launch" '[ ! -s "$LOG" ]'
PASYTRAY_RUNNING=0

# 场景 7: 首次 set 失败 → 不恢复, 恒返回 0
PACTL_VOL_LINE='front-left: 26341 / 40% / -23.75 dB, front-right: 26341 / 40% / -23.75 dB'
PACTL_SET_FAIL=1
: >"$PACTL_LOG"
check "set 失败返回 0" 'refresh_pasystray >/dev/null 2>&1'
check "set 失败不恢复" '[ "$(grep -c "^set-sink-volume" "$PACTL_LOG")" -eq 1 ]'
PACTL_SET_FAIL=0

# 静态守卫: _do_theme_change 必须刷新 pasystray, 且不得再重启它
check "_do_theme_change 调用 refresh_pasystray" \
    "sed -n '/^_do_theme_change() {/,/^}/p' \"\$SCRIPT\" | grep -q '^[[:space:]]*refresh_pasystray\$'"
check "_do_theme_change 不重启 pasystray" \
    "! grep -q 'restart pasystray' \"\$SCRIPT\""

rm -rf "$TMP"
exit $fail
