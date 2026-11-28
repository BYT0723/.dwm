#!/usr/bin/env bash
# tray notify 状态回归测试 (原 print_notification, 已迁到 systray):
#   A. dunstctl 返回未读数 → 可见 + tooltip 计数 + 黄色
#   B. 未读数为 0 → 隐藏
#   C. dunst 卡死 (dunstctl 不返回) → 必须限时返回, 不得拖停 tray_tick
#   D. dunstctl 失败 / 无输出 → 静默隐藏, 不得漏 stderr
#   E. 非纯数字输出 → 静默隐藏, 不得让 (( )) 报 syntax error
#
# 背景: tray_tick 是串行循环, 一个状态函数阻塞就冻结所有图标的刷新
# (amixer 已踩过, 见 status-volume-hang_test.sh)。dunstctl 走 D-Bus,
# dunst 卡住时默认要等到 D-Bus 超时; 旧代码没有 timeout, 也没有输出校验.
# 运行: bash tests/status-notification_test.sh

set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

TMPBIN=$(mktemp -d)
TMPD=$(mktemp -d)
trap 'rm -rf "$TMPBIN" "$TMPD"' EXIT
export PATH="$TMPBIN:$PATH"

printf '#!/bin/sh\n' >"$TMPBIN/xrdb"
chmod +x "$TMPBIN/xrdb"

# MOCK_DUNSTCTL_HANG: 不返回 (exec 保证 timeout 杀的就是持有管道的进程)
# MOCK_DUNSTCTL_COUNT: 正常输出; 未设置且未 HANG: 模拟 dunstctl 失败
cat >"$TMPBIN/dunstctl" <<'EOF'
#!/usr/bin/env bash
if [[ -n ${MOCK_DUNSTCTL_HANG:-} ]]; then
    exec sleep "$MOCK_DUNSTCTL_HANG"
fi
[[ -n ${MOCK_DUNSTCTL_COUNT:-} ]] || exit 1
printf '%s\n' "$MOCK_DUNSTCTL_COUNT"
EOF
chmod +x "$TMPBIN/dunstctl"

export DWM_TRAY_NO_DAEMON=1
export TRAY_CACHE_DIR="$TMPD/cache" TRAY_FIFO_DIR="$TMPD/fifo" TRAY_LOCK="$TMPD/lock"
source "$REPO/dwm-tray.sh"
yellow=Y white=W

fail=0
pass=0
ok() {
    pass=$((pass + 1))
    printf '  ok   %s\n' "$1"
}
no() {
    fail=$((fail + 1))
    printf '  FAIL %s\n' "$1"
}

echo "== A: 有未读 =="
MOCK_DUNSTCTL_COUNT=3 tray_state notify
[[ $_tv == 1 && $_tc == "$yellow" && $_tt == "Notifications: 3" ]] &&
    ok "visible + yellow + count" || no "visible + yellow + count ($_tv/$_tc/$_tt)"

echo "== B: 未读为 0 =="
MOCK_DUNSTCTL_COUNT=0 tray_state notify
[[ $_tv == 0 ]] && ok "hidden" || no "hidden ($_tv)"

echo "== C: dunst 卡死必须限时返回 =="
start=$(date +%s%N)
MOCK_DUNSTCTL_HANG=8 tray_state notify 2>/dev/null
elapsed=$(((($(date +%s%N) - start)) / 1000000))
((elapsed < 3000)) && ok "returns in ${elapsed}ms (< 3000ms)" || no "stalled ${elapsed}ms"
[[ $_tv == 0 ]] && ok "hidden, no partial state" || no "hidden, no partial state ($_tv)"

echo "== D: dunstctl 失败静默 =="
err=$(tray_state notify 2>&1 >/dev/null)
[[ -z $err ]] && ok "no stderr noise" || no "no stderr noise ($err)"
[[ $_tv == 0 ]] && ok "hidden" || no "hidden ($_tv)"

echo "== E: 非数字输出静默 =="
err=$(MOCK_DUNSTCTL_COUNT='3 4' tray_state notify 2>&1 >/dev/null)
[[ -z $err ]] && ok "no arithmetic error" || no "no arithmetic error ($err)"
[[ $_tv == 0 ]] && ok "hidden" || no "hidden ($_tv)"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
exit $((fail > 0))
