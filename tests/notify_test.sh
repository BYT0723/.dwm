#!/usr/bin/env bash
# utils/notify.sh 回归测试:
#   A. system-notify normal/critical → 进 history (不带 -c)
#   B. system-notify low → 瞬时状态, 自动 -c history-ignore
#   C. info-notify → 显式 -c history-ignore (normal 级即时反馈)
#   D. tool-notify → -c tools (dunstrc 已配 history_ignore)
#   E. 静态守卫: 瞬时/结果消息的分类不被改回
# 运行: bash tests/notify_test.sh

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LOG=$(mktemp)
trap 'rm -f "$LOG"' EXIT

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
check() { if eval "$2"; then ok "$1"; else no "$1"; fi; }

notify-send() { printf '%s\n' "$*" >>"$LOG"; }
# shellcheck source=../utils/notify.sh
source "$ROOT/utils/notify.sh"

last() { tail -n 1 "$LOG"; }

echo "A. system-notify 结果/错误进 history"
: >"$LOG"
system-notify normal "Title" "Body"
line=$(last)
check "A1 normal 不带 category" '[[ $line != *"-c "* ]]'
check "A2 normal 保留 urgency" '[[ $line == *"-u normal"* ]]'
check "A3 normal 保留 title/body" '[[ $line == *"Title"* && $line == *"Body"* ]]'
: >"$LOG"
system-notify critical "Boom" "detail"
line=$(last)
check "A4 critical 不带 category" '[[ $line != *"-c "* && $line == *"-u critical"* ]]'

echo "B. system-notify low 自动 history-ignore"
: >"$LOG"
system-notify low "Title" "Body"
line=$(last)
check "B1 low 带 history-ignore" '[[ $line == *"-c history-ignore"* ]]'
check "B2 low 保留 urgency" '[[ $line == *"-u low"* ]]'

echo "C. info-notify 显式不进 history"
: >"$LOG"
info-notify normal "Info" "detail"
line=$(last)
check "C1 info-notify 带 history-ignore" '[[ $line == *"-c history-ignore"* ]]'
check "C2 info-notify 保留 normal" '[[ $line == *"-u normal"* ]]'

echo "D. tool-notify 走 tools category"
: >"$LOG"
tool-notify low "Tool" "detail"
line=$(last)
check "D1 tool-notify 带 -c tools" '[[ $line == *"-c tools"* && $line == *"-u low"* ]]'

echo "E. 静态守卫 (分类不回退)"
SW="$ROOT/rofi/scripts/steam-workshop.sh"
QR="$ROOT/rofi/scripts/qrcode.sh"
SC="$ROOT/tools/screencast.sh"
STCMD="$ROOT/dwm-statuscmd.sh"
check "E1 下载中仍是 low (自动忽略)" 'grep -q "system-notify low \"Steam Workshop\" \"Downloading" "$SW"'
check "E2 No downloads yet 走 info-notify" 'grep -q "info-notify normal \"Steam Workshop\" \"No downloads yet\"" "$SW"'
check "E3 Update done 保留在 history" 'grep -q "system-notify normal \"Steam Workshop\" \"Update done\"" "$SW"'
check "E4 二维码 Saved 是完成结果 (normal)" 'grep -q "_notify normal \"Saved: \$png\"" "$QR"'
check "E5 录屏保存路径进 history" '! grep -q "history-ignore.*Recording stopped" "$SC"'
check "E6 RSS 未读数不进 history" 'grep -q "notify-send -c history-ignore -i rss" "$STCMD"'
check "E7 info-notify 用 history-ignore" 'grep -q "notify-send -c history-ignore -u \"\$1\"" "$ROOT/utils/notify.sh"'

printf '\n%d passed, %d failed\n' "$pass" "$fail"
((fail == 0))
