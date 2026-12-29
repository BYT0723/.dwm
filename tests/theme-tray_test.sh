#!/usr/bin/env bash
# theme.sh 托盘重启回归测试:
#   restart_snixembed 仅当 PATH 中存在 snixembed 时才调 launch restart;
#   restart_pasystray 仅在 pasystray 运行中才重启, 已关闭时不替用户拉起。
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
# 提取 restart_snixembed/restart_pasystray (theme.sh 顶层有 dispatcher, 不能整体 source)
sed -n '/^restart_snixembed() {/,/^}$/p;/^restart_pasystray() {/,/^}$/p' "$SCRIPT" >"$TMP/fn.sh"
if ! grep -q '^restart_snixembed() {' "$TMP/fn.sh"; then
    echo "FAIL: cannot extract restart_snixembed() from $SCRIPT"
    exit 1
fi
if ! grep -q '^restart_pasystray() {' "$TMP/fn.sh"; then
    echo "FAIL: cannot extract restart_pasystray() from $SCRIPT"
    fail=1
fi
source "$TMP/fn.sh"

LOG="$TMP/launch.log"
launch() { echo "$*" >>"$LOG"; } # 拦截, 不真启动
pgrep() { # 只模拟 pgrep -x pasystray; 其他查询交回真实 pgrep
    if [ "$1" = "-x" ] && [ "$2" = "pasystray" ]; then
        return "${PASYTRAY_RUNNING:-1}"
    fi
    command pgrep "$@"
}

# 场景 1: snixembed 存在
BIN="$TMP/bin"; mkdir -p "$BIN"
printf '#!/bin/sh\n' >"$BIN/snixembed"; chmod +x "$BIN/snixembed"
OLD_PATH="$PATH"; PATH="$BIN"
: >"$LOG"; restart_snixembed
PATH="$OLD_PATH"
check "snixembed 存在则 launch restart" 'grep -q "^restart snixembed snixembed$" "$LOG"'
check "仅 1 条调用" '[ "$(wc -l <"$LOG")" -eq 1 ]'

# 场景 2: snixembed 缺失
PATH="$TMP/empty"; mkdir -p "$PATH"
: >"$LOG"; restart_snixembed
PATH="$OLD_PATH"
check "snixembed 缺失则零调用" '[ ! -s "$LOG" ]'

check "恒返回 0" 'restart_snixembed >/dev/null 2>&1'

# 场景 3: pasystray 运行中 → 重启
PASYTRAY_RUNNING=0
: >"$LOG"; restart_pasystray
check "pasystray 运行中则 launch restart" 'grep -q "^restart pasystray pasystray$" "$LOG"'
check "pasystray 仅 1 条调用" '[ "$(wc -l <"$LOG")" -eq 1 ]'

# 场景 4: pasystray 未运行 → 不启动
PASYTRAY_RUNNING=1
: >"$LOG"; restart_pasystray
check "pasystray 未运行则零调用" '[ ! -s "$LOG" ]'
check "pasystray 恒返回 0" 'restart_pasystray >/dev/null 2>&1'

# 静态守卫: _do_theme_change 必须重启 pasystray
check "_do_theme_change 调用 restart_pasystray" \
    "sed -n '/^_do_theme_change() {/,/^}/p' \"\$SCRIPT\" | grep -q '^[[:space:]]*restart_pasystray\$'"

rm -rf "$TMP"
exit $fail
