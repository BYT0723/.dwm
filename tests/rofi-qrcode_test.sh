#!/usr/bin/env bash
# rofi/scripts/qrcode.sh 回归测试 (source + mock, 不启真实 rofi/yad/xclip)
#   S1  注册表: 6 项/无状态列
#   S2  handle_text: 生成且不读剪贴板
#   S3  ESC/空白 no-op
#   S4  handle_clipboard: 文本直生成 / 图片提示 / 空提示
#   S5  handle_multiline: yad 多行 → generate
#   S6  scan-clipboard: 成功/无图/无码
#   S7  scan-file: 选择/取消
#   S8  open-dir
#   S10 _show_qr / _show_text 动作
#   S11 内容类型识别
#   S12 类型分派 (mailto/geo/tel/Wi-Fi/vCard/MECARD/OTP)
#
# 运行: bash tests/rofi-qrcode_test.sh

set -uo pipefail

DWM=${DWM:-"$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"}
SCRIPT="$DWM/rofi/scripts/qrcode.sh"
pass=0
fail=0

ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$1"; }
no() { fail=$((fail + 1)); printf '  FAIL %s\n' "$1"; }
check() { if eval "$2"; then ok "$1"; else no "$1"; fi; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export TMP

export MOCK_TOOL="$TMP/qr-tool"
export MOCK_YAD="$TMP/yad"
export MOCK_YAD_LOG="$TMP/yad.log"
export MOCK_YAD_STDIN="$TMP/yad.stdin"
export MOCK_TOOL_LOG="$TMP/tool.log"
export MOCK_GEN_INPUT="$TMP/gen.input"
export MOCK_PNG="$TMP/fake.png"
export MOCK_XDG_LOG="$TMP/xdg.log"
export MOCK_XCLIP_LOG="$TMP/xclip.log"
export MOCK_XCLIP_STDIN="$TMP/xclip.stdin"
export MOCK_INPUT_CALLS="$TMP/input.calls"
export MOCK_DIR="$TMP"
printf 'png' >"$MOCK_PNG"

cat >"$MOCK_TOOL" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$MOCK_TOOL_LOG"
case "$1" in
generate) cat >"$MOCK_GEN_INPUT"; printf '%s\n' "$MOCK_PNG" ;;
clip-kind) printf '%s\n' "${MOCK_CLIP_KIND:-empty}" ;;
clip-text) printf '%s' "${MOCK_CLIP_TEXT:-}" ;;
scan-clipboard|scan) printf '%s\n' "${MOCK_SCAN_TEXT:-}"; exit "${MOCK_SCAN_RC:-0}" ;;
dir) printf '%s\n' "${MOCK_DIR:-/tmp}" ;;
esac
exit 0
EOF
chmod +x "$MOCK_TOOL"

cat >"$MOCK_YAD" <<'EOF'
#!/usr/bin/env bash
printf 'YAD:%s\n' "$*" >>"${MOCK_YAD_LOG:-/dev/null}"
case " $* " in
*" --file "*)
    [[ "${MOCK_YAD_CANCEL:-0}" == 1 ]] && exit 1
    printf '%s\n' "${MOCK_FILE:-}"
    exit 0
    ;;
*" --form "*)
    printf '%s%s' "${MOCK_MULTILINE:-}" $'\x1f'
    exit 0
    ;;
*" --text-info "*) cat >"${MOCK_YAD_STDIN:-/dev/null}" ;;
esac
exit "${MOCK_YAD_RC:-0}"
EOF
chmod +x "$MOCK_YAD"

cat >"$TMP/xdg-open" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$MOCK_XDG_LOG"
EOF
chmod +x "$TMP/xdg-open"

cat >"$TMP/xdg-mime" <<'EOF'
#!/usr/bin/env bash
case "${3:-}" in
x-scheme-handler/http | x-scheme-handler/https | x-scheme-handler/mailto | x-scheme-handler/geo | x-scheme-handler/webcal) printf 'mock.desktop\n' ;;
*) printf '\n' ;;
esac
EOF
chmod +x "$TMP/xdg-mime"
export PATH="$TMP:$PATH"

reset_logs() { : >"$MOCK_TOOL_LOG"; : >"$MOCK_YAD_LOG"; : >"$MOCK_YAD_STDIN"; : >"$MOCK_XDG_LOG"; : >"$MOCK_XCLIP_LOG"; : >"$MOCK_XCLIP_STDIN"; : >"$MOCK_INPUT_CALLS"; rm -f "$MOCK_GEN_INPUT"; }

# 常规 harness: mock 展示层, 只验证 handler 分派
run() {
    QRCODE_NO_DISPATCH=1 bash -c '
        source "$0" >/dev/null 2>&1 || exit 99
        QR_TOOL="$MOCK_TOOL"
        YAD="$MOCK_YAD"
        system-notify() { printf "NOTIFY:%s|%s|%s\n" "$1" "$2" "$3"; }
        info-notify() { printf "NOTIFY:%s|%s|%s\n" "$1" "$2" "$3"; }
        _show_qr() { printf "SHOW_QR:%s|%s\n" "$1" "$2"; }
        _show_text() { printf "SHOW_TEXT:%s\n" "$1"; }
        eval "$1"
    ' "$SCRIPT" "$1"
}

# 真实展示层 harness: 只 mock yad 与 xclip/xdg-open
run_raw() {
    QRCODE_NO_DISPATCH=1 bash -c '
        source "$0" >/dev/null 2>&1 || exit 99
        QR_TOOL="$MOCK_TOOL"
        YAD="$MOCK_YAD"
        system-notify() { printf "NOTIFY:%s|%s|%s\n" "$1" "$2" "$3"; }
        info-notify() { printf "NOTIFY:%s|%s|%s\n" "$1" "$2" "$3"; }
        xclip() { printf "%s" "$*" >>"$MOCK_XCLIP_LOG"; printf "|stdin=" >>"$MOCK_XCLIP_LOG"; cat >>"$MOCK_XCLIP_STDIN"; printf "\n" >>"$MOCK_XCLIP_LOG"; }
        eval "$1"
    ' "$SCRIPT" "$1"
}

# ---------------- S1 注册表 ----------------
out=$(run 'printf "%s\n" "${MODULE_KEYS[*]}"; for k in "${MODULE_KEYS[@]}"; do printf "%s" "${MODULE_STATUS[$k]}"; done; printf "\n"')
check "S1 注册 6 项且包含三生成入口" '[[ "$(sed -n 1p <<< "$out")" == "text clipboard multiline scan-clipboard scan-file open-dir" ]]'
check "S1b 子菜单无状态列" '[[ -z "$(sed -n 2p <<< "$out")" ]]'

# ---------------- S2 handle_text ----------------
reset_logs
out=$(run 'module_input() { printf "hello qr"; }; handle_text')
check "S2 文本生成走 _show_qr" '[[ "$out" == "SHOW_QR:$MOCK_PNG|hello qr" ]]'
check "S2b 文本原样传给 generate" '[[ -f "$MOCK_GEN_INPUT" && "$(cat "$MOCK_GEN_INPUT")" == "hello qr" ]]'
check "S2c 文本入口不读剪贴板" '! grep -q "clip-" "$MOCK_TOOL_LOG"'

# ---------------- S3 no-op ----------------
reset_logs
out=$(run 'module_input() { return 1; }; handle_text')
check "S3 ESC no-op" '[[ -z "$out" ]]'
check "S3b ESC 不生成" '! grep -q generate "$MOCK_TOOL_LOG"'

reset_logs
out=$(run 'module_input() { printf "   "; }; handle_text')
check "S3c 空白 no-op" '[[ -z "$out" ]] && ! grep -q generate "$MOCK_TOOL_LOG"'

# ---------------- S4 handle_clipboard ----------------
reset_logs
export MOCK_CLIP_KIND=text MOCK_CLIP_TEXT='clip text'
out=$(run 'module_input() { echo CALLED >> "$MOCK_INPUT_CALLS"; }; handle_clipboard')
check "S4 剪贴板文本直生成" '[[ "$out" == "SHOW_QR:$MOCK_PNG|clip text" ]]'
check "S4b 不弹输入框" '[[ ! -s "$MOCK_INPUT_CALLS" ]]'
check "S4c 走 clip-kind/clip-text/generate" 'grep -q "^clip-kind$" "$MOCK_TOOL_LOG" && grep -q "^clip-text$" "$MOCK_TOOL_LOG" && grep -q "^generate$" "$MOCK_TOOL_LOG"'

reset_logs
export MOCK_CLIP_KIND=image
out=$(run 'handle_clipboard')
check "S4d 图片提示改用 Scan" 'grep -qi "NOTIFY:normal" <<< "$out" && grep -qi "image" <<< "$out"'
check "S4e 图片不生成" '! grep -q generate "$MOCK_TOOL_LOG"'

reset_logs
export MOCK_CLIP_KIND=empty
out=$(run 'handle_clipboard')
check "S4f 空剪贴板提示" 'grep -qi "no text" <<< "$out"'

# ---------------- S5 handle_multiline ----------------
reset_logs
export MOCK_MULTILINE=$'line1\nline2'
printf 'line1\nline2' >"$TMP/expected"
out=$(run 'handle_multiline')
check "S5 多行编辑器 → generate" '[[ "$out" == "SHOW_QR:$MOCK_PNG|"* ]] && cmp -s "$MOCK_GEN_INPUT" "$TMP/expected"'
check "S5b 调 yad --form" 'grep -q -- "--form" "$MOCK_YAD_LOG"'

# ---------------- S6 scan-clipboard ----------------
reset_logs
export MOCK_SCAN_RC=0 MOCK_SCAN_TEXT='https://decode.example'
out=$(run 'handle_scan_clipboard')
check "S6 解码成功 → _show_text" '[[ "$out" == "SHOW_TEXT:https://decode.example" ]]'

export MOCK_SCAN_RC=2
out=$(run 'handle_scan_clipboard')
check "S6b 无图提示" 'grep -qi "no image" <<< "$out"'

export MOCK_SCAN_RC=1
out=$(run 'handle_scan_clipboard')
check "S6c 无码提示" 'grep -qi "no qr" <<< "$out"'

# ---------------- S7 scan-file ----------------
reset_logs
export MOCK_SCAN_RC=0 MOCK_SCAN_TEXT='file payload'
export MOCK_FILE="$TMP/pick.png"
printf 'x' >"$MOCK_FILE"
out=$(run 'handle_scan_file')
check "S7 选文件 → 解码" '[[ "$out" == "SHOW_TEXT:file payload" ]]'
check "S7b 调 yad --file" 'grep -q -- "--file" "$MOCK_YAD_LOG"'

export MOCK_YAD_CANCEL=1
out=$(run 'handle_scan_file')
check "S7c 取消 no-op" '[[ -z "$out" ]]'
unset MOCK_YAD_CANCEL

# ---------------- S8 open-dir ----------------
reset_logs
out=$(run 'handle_open_dir; sleep 0.2')
check "S8 打开输出目录" 'grep -qx "$MOCK_DIR" "$MOCK_XDG_LOG"'

# ---------------- S10 展示层动作 ----------------
reset_logs
out=$(run_raw '_show_text "https://example.com/a"; sleep 0.2')
check "S10 URL 直接用 xdg-open 打开" 'grep -qx "https://example.com/a" "$MOCK_XDG_LOG"'
check "S10a URL 不再弹文本窗口" '! grep -q -- "--text-info" "$MOCK_YAD_LOG"'

reset_logs
out=$(run_raw '_show_text "plain text"')
check "S10b 文本走 yad 文本窗口" 'grep -q -- "--text-info" "$MOCK_YAD_LOG"'
check "S10b2 无 Open URL 按钮" '! grep -q "Open URL" "$MOCK_YAD_LOG"'
check "S10b3 文本不调用 xdg-open" '[[ ! -s "$MOCK_XDG_LOG" ]]'

reset_logs
export MOCK_YAD_RC=2
out=$(run_raw '_show_text "plain text"')
check "S10b4 文本窗口 Copy text" '[[ "$(cat "$MOCK_XCLIP_STDIN")" == "plain text" ]]'
unset MOCK_YAD_RC

reset_logs
export MOCK_YAD_RC=2
out=$(run_raw '_show_qr "$MOCK_PNG" "hello"')
check "S10c Copy image 复制图片" 'grep -q -- "-t image/png -i $MOCK_PNG" "$MOCK_XCLIP_LOG"'

reset_logs
export MOCK_YAD_RC=3
out=$(run_raw '_show_qr "$MOCK_PNG" "hello"')
check "S10d Copy path 复制文件路径" '[[ "$(cat "$MOCK_XCLIP_STDIN")" == "$MOCK_PNG" ]]'

reset_logs
export MOCK_YAD_RC=0
out=$(run_raw '_show_qr "$MOCK_PNG" "hello"')
check "S10e yad 传入图片文件且按原尺寸显示" 'grep -q -- "--picture" "$MOCK_YAD_LOG" && grep -q -- "--filename=$MOCK_PNG" "$MOCK_YAD_LOG" && grep -q -- "--size=orig" "$MOCK_YAD_LOG" && ! grep -q -- "--size=fit" "$MOCK_YAD_LOG"'
unset MOCK_YAD_RC

# ---------------- S11 内容类型识别 ----------------
kind_of() {
    printf '%s' "$1" >"$TMP/kind.input"
    run 'printf "%s" "$(_qr_kind "$(cat "$TMP/kind.input")")"'
}

check "S11 URL" '[[ "$(kind_of "https://example.com")" == url ]]'
check "S11b email" '[[ "$(kind_of "mailto:a@b.c")" == email ]]'
check "S11c geo" '[[ "$(kind_of "geo:1,2")" == geo ]]'
check "S11d webcal" '[[ "$(kind_of "webcal://example.com/cal")" == webcal ]]'
check "S11e phone" '[[ "$(kind_of "tel:+123")" == phone ]]'
check "S11f SMS" '[[ "$(kind_of "sms:+123")" == sms ]]'
check "S11g Wi-Fi (大小写无关)" '[[ "$(kind_of "wifi:T:WPA;S:x;P:y;;")" == wifi ]]'
check "S11h vCard" '[[ "$(kind_of "BEGIN:VCARD")" == vcard ]]'
check "S11i MECARD" '[[ "$(kind_of "MECARD:N:Doe,Jane;;")" == mecard ]]'
check "S11j OTP" '[[ "$(kind_of "otpauth://totp/A:b?secret=S")" == otp ]]'
check "S11k Bitcoin" '[[ "$(kind_of "bitcoin:abc")" == bitcoin ]]'
check "S11l Calendar" '[[ "$(kind_of "BEGIN:VEVENT")" == calendar ]]'
check "S11m 纯文本" '[[ "$(kind_of "hello")" == text ]]'

# ---------------- S12 类型分派 ----------------
reset_logs
out=$(run_raw '_show_text "mailto:a@b.c"; sleep 0.2')
check "S12 mailto 直接打开" 'grep -qx "mailto:a@b.c" "$MOCK_XDG_LOG"'

reset_logs
out=$(run_raw '_show_text "geo:1,2"; sleep 0.2')
check "S12b geo 直接打开" 'grep -qx "geo:1,2" "$MOCK_XDG_LOG"'

reset_logs
out=$(run_raw '_show_text "tel:+123"')
check "S12c 无 handler 的 tel 弹文本窗口" 'grep -q "Decoded QR — Phone" "$MOCK_YAD_LOG" && grep -q "tel:+123" "$MOCK_YAD_STDIN"'
check "S12d tel 不调用 xdg-open" '[[ ! -s "$MOCK_XDG_LOG" ]]'

reset_logs
out=$(run_raw '_show_text "WIFI:T:WPA;S:MyNet;P:s3cret;;"')
check "S12e Wi-Fi 解析摘要" 'grep -q "SSID: MyNet" "$MOCK_YAD_STDIN" && grep -q "Password: s3cret" "$MOCK_YAD_STDIN"'
check "S12f Wi-Fi 按钮" 'grep -q "Copy password:2" "$MOCK_YAD_LOG" && grep -q "Copy raw:3" "$MOCK_YAD_LOG"'

reset_logs
export MOCK_YAD_RC=2
out=$(run_raw '_show_text "WIFI:T:WPA;S:MyNet;P:s3cret;;"')
check "S12g Copy password" '[[ "$(cat "$MOCK_XCLIP_STDIN")" == "s3cret" ]]'
unset MOCK_YAD_RC

reset_logs
out=$(run_raw '_show_text "WIFI:S:My\\;Net;P:a\\:b;;"')
check "S12h Wi-Fi 转义还原" 'grep -q "SSID: My;Net" "$MOCK_YAD_STDIN" && grep -q "Password: a:b" "$MOCK_YAD_STDIN"'

reset_logs
printf 'BEGIN:VCARD\nFN:Jane Doe\nTEL:+123\nEMAIL:j@x\nEND:VCARD' >"$TMP/vcard"
out=$(run_raw '_show_text "$(cat "$TMP/vcard")"')
check "S12i vCard 解析" 'grep -q "Name: Jane Doe" "$MOCK_YAD_STDIN" && grep -q "Phone: +123" "$MOCK_YAD_STDIN" && grep -q "Email: j@x" "$MOCK_YAD_STDIN"'
check "S12j vCard Copy raw" 'grep -q "Copy raw:2" "$MOCK_YAD_LOG"'

reset_logs
out=$(run_raw '_show_text "MECARD:N:Doe,Jane;TEL:+123;;"')
check "S12k MECARD 解析" 'grep -q "Name: Jane Doe" "$MOCK_YAD_STDIN" && grep -q "Phone: +123" "$MOCK_YAD_STDIN"'

reset_logs
out=$(run_raw '_show_text "otpauth://totp/ACME:alice?secret=JBSWY3DPEHPK3PXP&issuer=ACME"')
check "S12l OTP 摘要且掩码" 'grep -q "Issuer: ACME" "$MOCK_YAD_STDIN" && grep -q "Account: alice" "$MOCK_YAD_STDIN" && grep -q "Secret: ••••••" "$MOCK_YAD_STDIN" && ! grep -q "JBSW" "$MOCK_YAD_STDIN"'
check "S12m OTP Copy secret 按钮" 'grep -q "Copy secret:2" "$MOCK_YAD_LOG"'

reset_logs
export MOCK_YAD_RC=2
out=$(run_raw '_show_text "otpauth://totp/ACME:alice?secret=JBSWY3DPEHPK3PXP&issuer=ACME"')
check "S12n Copy secret" '[[ "$(cat "$MOCK_XCLIP_STDIN")" == "JBSWY3DPEHPK3PXP" ]]'
unset MOCK_YAD_RC

# query 按 & 切分, 不能做路径名展开 (issuer=* 不应被 glob 成文件名)
reset_logs
printf x >"$TMP/issuer=EXPANDED"
out=$(run_raw 'cd "$TMP"; _show_text "otpauth://totp/A:b?secret=S&issuer=*"')
check "S12o OTP query 不做 glob 展开" 'grep -q "Issuer: \*" "$MOCK_YAD_STDIN" && ! grep -q "Issuer: EXPANDED" "$MOCK_YAD_STDIN"'

printf '\n%d passed, %d failed\n' "$pass" "$fail"
((fail == 0))
