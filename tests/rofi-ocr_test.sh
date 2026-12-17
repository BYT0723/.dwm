#!/usr/bin/env bash
# rofi/scripts/ocr.sh 回归测试
#   T1 注册表
#   T2-T9 剪贴板流程 (成功/无图/空文本/失败/复制按钮/无 yad 回退/缺 CLI/缺 xclip)
#   T10-T12 选区流程 (成功/取消/缺 maim)
#
# 运行: bash tests/rofi-ocr_test.sh

set -uo pipefail

DWM=${DWM:-"$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"}
SCRIPT="$DWM/rofi/scripts/ocr.sh"

fail=0
pass=0

ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$1"; }
no() { fail=$((fail + 1)); printf '  FAIL %s\n' "$1"; }
check() { if eval "$2"; then ok "$1"; else no "$1"; fi; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export TMP

# mock OCR CLI: 记录参数, 输出 MOCK_TOOL_OUT, 可设 MOCK_TOOL_RC / MOCK_TOOL_ERR
cat > "$TMP/ocr-tool" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$MOCK_TOOL_LOG"
[[ -n "${MOCK_TOOL_ERR:-}" ]] && printf '%s\n' "$MOCK_TOOL_ERR" >&2
if [[ -n "${MOCK_TOOL_RC:-}" ]]; then exit "$MOCK_TOOL_RC"; fi
printf '%s' "${MOCK_TOOL_OUT:-}"
EOF
chmod +x "$TMP/ocr-tool"

# mock yad: 记录参数, 把 stdin 存到文件, 退出码 MOCK_YAD_RC
cat > "$TMP/yad" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$MOCK_YAD_LOG"
cat > "$MOCK_YAD_STDIN"
exit "${MOCK_YAD_RC:-0}"
EOF
chmod +x "$TMP/yad"

# mock xclip: 记录参数, 把 stdin 存到文件; -t TARGETS 时输出 MOCK_XCLIP_TARGETS
cat > "$TMP/xclip" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$MOCK_XCLIP_LOG"
if [[ " $* " == *" -t TARGETS "* ]]; then
    printf '%s' "${MOCK_XCLIP_TARGETS:-}"
    exit "${MOCK_XCLIP_TARGETS_RC:-0}"
fi
cat > "$MOCK_XCLIP_STDIN"
EOF
chmod +x "$TMP/xclip"

# mock maim: -s <out> 写一个假 PNG; MOCK_MAIM_CANCEL=1 模拟取消
cat > "$TMP/maim" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$MOCK_MAIM_LOG"
if [[ -n "${MOCK_MAIM_CANCEL:-}" ]]; then exit 1; fi
last="${!#}"
printf 'fake-png' > "$last"
EOF
chmod +x "$TMP/maim"

export OCR_TOOL="$TMP/ocr-tool"
export YAD="$TMP/yad"
export XCLIP="$TMP/xclip"
export MAIM="$TMP/maim"
export MOCK_TOOL_LOG="$TMP/tool.log"
export MOCK_YAD_LOG="$TMP/yad.log"
export MOCK_YAD_STDIN="$TMP/yad.stdin"
export MOCK_XCLIP_LOG="$TMP/xclip.log"
export MOCK_XCLIP_STDIN="$TMP/xclip.stdin"
export MOCK_MAIM_LOG="$TMP/maim.log"

reset_logs() {
    : > "$MOCK_TOOL_LOG"
    : > "$MOCK_YAD_LOG"
    : > "$MOCK_YAD_STDIN"
    : > "$MOCK_XCLIP_LOG"
    : > "$MOCK_XCLIP_STDIN"
    : > "$MOCK_MAIM_LOG"
}

run() {
    OCR_NO_DISPATCH=1 bash -c '
        source "$0" >/dev/null 2>&1 || exit 99
        system-notify() { printf "NOTIFY:%s|%s|%s\n" "$1" "$2" "$3"; }
        info-notify() { printf "INFO:%s|%s|%s\n" "$1" "$2" "$3"; }
        eval "$1"
    ' "$SCRIPT" "$1"
}

# ================ T1: 注册表 ================
printf '\n[T1] 注册表\n'

out=$(run 'printf "%s\n" "${MODULE_KEYS[*]}"; for k in "${MODULE_KEYS[@]}"; do printf "%s|%s|%s\n" "${MODULE_LABEL[$k]}" "${MODULE_ICON[$k]}" "${MODULE_STATUS[$k]:-}"; done')
check "T1 注册表两项且顺序正确" '[[ "$(sed -n 1p <<<"$out")" == "clipboard select" ]]'
check "T1b clipboard 标签/图标/无状态" '[[ "$(sed -n 2p <<<"$out")" == "Clipboard|󰆒|" ]]'
check "T1c select 标签/图标/无状态" '[[ "$(sed -n 3p <<<"$out")" == "Screen selection|󰩭|" ]]'

# ================ T2: 剪贴板识别成功 ================
printf '\n[T2-T9] 剪贴板流程\n'

reset_logs
out=$(MOCK_TOOL_OUT="Hello OCR" run 'handle_clipboard')
check "T2 CLI 收到 --clipboard" 'grep -qx -- "--clipboard" "$MOCK_TOOL_LOG"'
check "T2b yad 显示识别文本" '[[ "$(<"$MOCK_YAD_STDIN")" == "Hello OCR" ]]'
check "T2c yad --text-info 参数/标题/复制按钮" 'grep -q -- "--text-info" "$MOCK_YAD_LOG" && grep -q -- "--title=OCR" "$MOCK_YAD_LOG" && grep -q -- "Copy text:2" "$MOCK_YAD_LOG"'
check "T2d 默认关闭不复制不通知" '[[ ! -s "$MOCK_XCLIP_STDIN" ]] && [[ -z "$out" ]]'

reset_logs
out=$(MOCK_TOOL_RC=2 MOCK_TOOL_ERR="ocr: clipboard contains no image" run 'handle_clipboard')
check "T3 rc=2 → info-notify 无图提示" '[[ "$out" == "INFO:normal|OCR|ocr: clipboard contains no image" ]]'
check "T3b 不弹 yad" '[[ ! -s "$MOCK_YAD_LOG" ]]'

reset_logs
out=$(MOCK_TOOL_OUT=$'  \n\t' run 'handle_clipboard')
check "T4 空输出 → info-notify No text recognized." '[[ "$out" == "INFO:normal|OCR|No text recognized." ]]'
check "T4b 不弹 yad" '[[ ! -s "$MOCK_YAD_LOG" ]]'

reset_logs
out=$(MOCK_TOOL_RC=1 MOCK_TOOL_ERR="tesseract failed" run 'handle_clipboard')
check "T5 CLI 失败 → critical 带 stderr" '[[ "$out" == "NOTIFY:critical|OCR|tesseract failed" ]]'
check "T5b 不弹 yad" '[[ ! -s "$MOCK_YAD_LOG" ]]'

reset_logs
out=$(MOCK_TOOL_OUT="Hello OCR" MOCK_YAD_RC=2 run 'handle_clipboard')
check "T6 复制按钮 → xclip 收到文本" '[[ "$(<"$MOCK_XCLIP_STDIN")" == "Hello OCR" ]]'
check "T6b xclip -selection clipboard" 'grep -q -- "-selection clipboard" "$MOCK_XCLIP_LOG"'
check "T6c low 通知 Copied to clipboard" '[[ "$out" == "NOTIFY:low|OCR|Copied to clipboard" ]]'

reset_logs
out=$(YAD="$TMP/no-yad" MOCK_TOOL_OUT="auto copy" run 'handle_clipboard')
check "T7 无 yad → 自动复制" '[[ "$(<"$MOCK_XCLIP_STDIN")" == "auto copy" ]]'
check "T7b low 通知" '[[ "$out" == "NOTIFY:low|OCR|Copied to clipboard" ]]'

reset_logs
out=$(OCR_TOOL="$TMP/missing-ocr" run 'handle_clipboard')
check "T8 缺 OCR CLI → critical" '[[ "$out" == "NOTIFY:critical|OCR|OCR CLI not found: $TMP/missing-ocr" ]]'
check "T8b 不弹 yad" '[[ ! -s "$MOCK_YAD_LOG" ]]'

reset_logs
out=$(XCLIP="$TMP/missing-xclip" MOCK_TOOL_OUT="text" MOCK_YAD_RC=2 run 'handle_clipboard')
check "T9 缺 xclip → 通知 xclip not installed." '[[ "$out" == "NOTIFY:normal|OCR|xclip not installed." ]]'

# ================ T10-T12: 选区流程 ================
printf '\n[T10-T12] 选区流程\n'

reset_logs
out=$(MOCK_TOOL_OUT="screen text" run 'handle_select')
check "T10 maim -s 启动选区" 'grep -q -- "^-s " "$MOCK_MAIM_LOG"'
t10_tmp=$(sed -n 's/^-s //p' "$MOCK_MAIM_LOG" | head -1)
check "T10b CLI 收到选区截图路径" 'grep -qx -- "$t10_tmp" "$MOCK_TOOL_LOG"'
check "T10c yad 显示识别文本" '[[ "$(<"$MOCK_YAD_STDIN")" == "screen text" ]]'
check "T10d 临时截图已清理" '[[ -n "$t10_tmp" ]] && [[ ! -e "$t10_tmp" ]]'

reset_logs
out=$(MOCK_MAIM_CANCEL=1 run 'handle_select')
check "T11 选区取消 → 静默" '[[ -z "$out" ]]'
check "T11b 取消不调用 CLI" '[[ ! -s "$MOCK_TOOL_LOG" ]]'
check "T11c 取消不弹 yad" '[[ ! -s "$MOCK_YAD_LOG" ]]'

reset_logs
out=$(MAIM="$TMP/missing-maim" run 'handle_select')
check "T12 缺 maim → critical" '[[ "$out" == "NOTIFY:critical|OCR|maim not found." ]]'

# ================ T13: 启动入口 (剪贴板无图片跳过菜单) ================
printf '\n[T13] 启动入口\n'

reset_logs
out=$(MOCK_XCLIP_TARGETS=$'text/plain\nUTF8_STRING' run 'module_loop() { echo MENU; }; handle_select() { echo SELECTED; }; _run_entry')
check "T13 剪贴板非图片 → 直接选区不看菜单" '[[ "$out" == "SELECTED" ]]'

reset_logs
out=$(MOCK_XCLIP_TARGETS="" run 'module_loop() { echo MENU; }; handle_select() { echo SELECTED; }; _run_entry')
check "T13b 空剪贴板 → 直接选区" '[[ "$out" == "SELECTED" ]]'

reset_logs
out=$(XCLIP="$TMP/missing-xclip" run 'module_loop() { echo MENU; }; handle_select() { echo SELECTED; }; _run_entry')
check "T13c 缺 xclip → 直接选区" '[[ "$out" == "SELECTED" ]]'

reset_logs
out=$(MOCK_XCLIP_TARGETS=$'image/png\ntext/plain' run 'module_loop() { echo MENU; }; handle_select() { echo SELECTED; }; _run_entry')
check "T13d 剪贴板有图片 → 显示菜单" '[[ "$out" == "MENU" ]]'

check "T13e 主入口调用 _run_entry" 'grep -q "OCR_NO_DISPATCH.*_run_entry" "$SCRIPT"'

printf '\n%d passed, %d failed\n' "$pass" "$fail"
((fail == 0))
