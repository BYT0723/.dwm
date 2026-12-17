#!/usr/bin/env bash
# rofi/scripts/media-transform.sh 回归测试 (source + mock, 不启真实 rofi/yazi/yad/xclip/magick)
#   T1 注册表: 5 个操作, 无状态列
#   T2 操作 → Clipboard 子菜单 → CLI --clipboard + 成功通知
#   T3 操作参数正确 (flip v / rotate 90 / 180 / 270)
#   T4 取消/无选择静默
#   T5 文件流: Yazi chooser 成功/取消, 起始目录
#   T6 Yazi 不可用回退 yad; yad 取消静默
#   T7 CLI 失败 → critical 通知带 stderr
#   T8 缺 magick / 缺 CLI → critical 通知
#   T9 剪贴板非图片 → 跳过来源子菜单直接文件选择
#   T10 转换成功后打开输出图片 (失败/取消不打开)
#
# 运行: bash tests/rofi-media-transform_test.sh

set -uo pipefail

DWM=${DWM:-"$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"}
SCRIPT="$DWM/rofi/scripts/media-transform.sh"
pass=0
fail=0

ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$1"; }
no() { fail=$((fail + 1)); printf '  FAIL %s\n' "$1"; }
check() { if eval "$2"; then ok "$1"; else no "$1"; fi; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export TMP

export HOME="$TMP/home"
mkdir -p "$HOME/Pictures"

export MOCK_TOOL="$TMP/media-transform-tool"
export MOCK_TOOL_LOG="$TMP/tool.log"
export MOCK_TOOL_OUT="$TMP/out.png"
export MOCK_YAD="$TMP/yad"
export MOCK_YAD_LOG="$TMP/yad.log"
export MOCK_YAZI="$TMP/yazi"
export MOCK_YAZI_LOG="$TMP/yazi.log"
export MOCK_YAZI_PICKED="$TMP/picked-yazi.png"
export MOCK_FILE="$TMP/picked-yad.png"
export MOCK_TERM="$TMP/term"
export MOCK_MAGICK="$TMP/magick"
export MOCK_XCLIP="$TMP/xclip"
export MOCK_XOPEN="$TMP/xdg-open"
export MOCK_XOPEN_LOG="$TMP/xopen.log"
export MOCK_PICKED="$TMP/picked.png"
export MOCK_SUBMENU_LOG="$TMP/submenu.log"
export MEDIA_TRANSFORM_TOOL="$MOCK_TOOL"
export YAD="$MOCK_YAD"
export YAZI_CMD="$MOCK_YAZI"
export XCLIP="$MOCK_XCLIP"
export TERMINAL="$MOCK_TERM"
export TERM=xterm-256color
export MAGICK_CMD="$MOCK_MAGICK"
export XOPEN="$MOCK_XOPEN"

cat >"$MOCK_TOOL" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$MOCK_TOOL_LOG"
if [[ "${MOCK_TOOL_RC:-0}" != 0 ]]; then
    printf '%s\n' "${MOCK_TOOL_ERR:-mock failure}" >&2
    exit "${MOCK_TOOL_RC}"
fi
printf '%s\n' "$MOCK_TOOL_OUT"
EOF
chmod +x "$MOCK_TOOL"
printf 'png' >"$MOCK_TOOL_OUT"

cat >"$MOCK_MAGICK" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$MOCK_MAGICK"

cat >"$MOCK_YAD" <<'EOF'
#!/usr/bin/env bash
printf 'YAD:%s\n' "$*" >>"$MOCK_YAD_LOG"
case " $* " in
*" --file "*)
    [[ "${MOCK_YAD_CANCEL:-0}" == 1 ]] && exit 1
    printf '%s\n' "${MOCK_FILE:-}"
    exit 0
    ;;
esac
exit 0
EOF
chmod +x "$MOCK_YAD"

cat >"$MOCK_YAZI" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$MOCK_YAZI_LOG"
chooser=""
for arg in "$@"; do
    case "$arg" in
    --chooser-file=*) chooser="${arg#--chooser-file=}" ;;
    esac
done
if [[ "${MOCK_YAZI_CANCEL:-0}" != 1 && -n "$chooser" ]]; then
    printf '%s\n' "${MOCK_PICKED:-}" >"$chooser"
fi
exit 0
EOF
chmod +x "$MOCK_YAZI"

cat >"$MOCK_TERM" <<'EOF'
#!/usr/bin/env bash
exec "$@"
EOF
chmod +x "$MOCK_TERM"

cat >"$MOCK_XCLIP" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "${MOCK_CLIPBOARD_TARGETS-image/png}"
EOF
chmod +x "$MOCK_XCLIP"

cat >"$MOCK_XOPEN" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$MOCK_XOPEN_LOG"
exit 0
EOF
chmod +x "$MOCK_XOPEN"
printf 'png' >"$MOCK_FILE"
printf 'png' >"$MOCK_PICKED"
printf 'png' >"$MOCK_YAZI_PICKED"

reset_logs() {
    : >"$MOCK_TOOL_LOG"
    : >"$MOCK_YAD_LOG"
    : >"$MOCK_YAZI_LOG"
    : >"$MOCK_SUBMENU_LOG"
    : >"$MOCK_XOPEN_LOG"
}

wait_xopen() {
    local i
    for i in {1..100}; do
        grep -qxF -- "$1" "$MOCK_XOPEN_LOG" 2>/dev/null && return 0
        sleep 0.01
    done
    return 1
}

run() {
    MEDIA_TRANSFORM_NO_DISPATCH=1 bash -c '
        source "$0" >/dev/null 2>&1 || exit 99
        system-notify() { printf "NOTIFY:%s|%s|%s\n" "$1" "$2" "$3"; }
        info-notify() { printf "INFO:%s|%s|%s\n" "$1" "$2" "$3"; }
        module_sub_rofi() {
            printf "%s\n" "${MOCK_SUBMENU:-}"
            printf "called\n" >>"$MOCK_SUBMENU_LOG"
        }
        eval "$1"
    ' "$SCRIPT" "$1"
}

# ---------------- T1 注册表 ----------------

if [[ -f "$SCRIPT" ]]; then
    out=$(run 'printf "%s\n" "${MODULE_KEYS[*]}"; for k in "${MODULE_KEYS[@]}"; do printf "%s|%s|%s\n" "${MODULE_LABEL[$k]}" "${MODULE_ICON[$k]}" "${MODULE_STATUS[$k]:-}"; done')
    keys=$(sed -n 1p <<< "$out")
    check "T1 注册 5 个操作" '[[ "$keys" == "flip-h flip-v rot180 rot90 rot270" ]]'
    check "T1b 标签正确" 'grep -qx "Flip Horizontal (mirror)|.*|" <<< "$out" && grep -qx "Flip Vertical|.*|" <<< "$out" && grep -qx "Rotate 180°|.*|" <<< "$out" && grep -qx "Rotate 90° Clockwise|.*|" <<< "$out" && grep -qx "Rotate 270° Clockwise|.*|" <<< "$out"'
    check "T1c 每项都有图标" 'awk -F"|" "NR>1 && \$2 == \"\" { exit 1 }" <<< "$out"'
    check "T1d 无状态列" 'awk -F"|" "NR>1 && \$3 != \"\" { exit 1 }" <<< "$out"'
else
    no "T1 包装器存在"
fi

# ---------------- T2 Clipboard 流/success ----------------

reset_logs
out=$(MOCK_SUBMENU=Clipboard run 'handle_flip_h')
check "T2 Clipboard 调用 CLI --clipboard" 'grep -qx "flip h --clipboard" "$MOCK_TOOL_LOG"'
check "T2b 成功通知 normal|Media Transform|路径" '[[ "$out" == "NOTIFY:normal|Media Transform|$MOCK_TOOL_OUT" ]]'
check "T2c 剪贴板含图片保留来源子菜单" '[[ -s "$MOCK_SUBMENU_LOG" ]]'
check "T2d 转换成功后打开输出图片" 'wait_xopen "$MOCK_TOOL_OUT"'

# ---------------- T3 其他操作参数 ----------------

reset_logs
out=$(MOCK_SUBMENU=Clipboard run 'handle_flip_v')
check "T3 flip v 参数" 'grep -qx "flip v --clipboard" "$MOCK_TOOL_LOG"'
check "T3b flip v 成功通知" '[[ "$out" == "NOTIFY:normal|Media Transform|$MOCK_TOOL_OUT" ]]'
wait_xopen "$MOCK_TOOL_OUT" || true

reset_logs
out=$(MOCK_SUBMENU=Clipboard run 'handle_rot180')
check "T3c rotate 180 参数" 'grep -qx "rotate 180 --clipboard" "$MOCK_TOOL_LOG"'
check "T3d rotate 180 成功通知" '[[ "$out" == "NOTIFY:normal|Media Transform|$MOCK_TOOL_OUT" ]]'
wait_xopen "$MOCK_TOOL_OUT" || true

reset_logs
out=$(MOCK_SUBMENU=Clipboard run 'handle_rot90')
check "T3e rotate 90 参数" 'grep -qx "rotate 90 --clipboard" "$MOCK_TOOL_LOG"'
check "T3f rotate 90 成功通知" '[[ "$out" == "NOTIFY:normal|Media Transform|$MOCK_TOOL_OUT" ]]'
wait_xopen "$MOCK_TOOL_OUT" || true

reset_logs
out=$(MOCK_SUBMENU=Clipboard run 'handle_rot270')
check "T3g rotate 270 参数" 'grep -qx "rotate 270 --clipboard" "$MOCK_TOOL_LOG"'
check "T3h rotate 270 成功通知" '[[ "$out" == "NOTIFY:normal|Media Transform|$MOCK_TOOL_OUT" ]]'
wait_xopen "$MOCK_TOOL_OUT" || true

# ---------------- T4 取消静默 ----------------

reset_logs
out=$(MOCK_SUBMENU='' run 'handle_flip_h')
check "T4 来源子菜单取消 → 无输出" '[[ -z "$out" ]]'
check "T4b 不调用 CLI" '[[ ! -s "$MOCK_TOOL_LOG" ]]'
check "T4c 取消不打开图片" '[[ ! -s "$MOCK_XOPEN_LOG" ]]'

# ---------------- T5 文件流 (Yazi) ----------------

reset_logs
out=$(MOCK_SUBMENU='Image file…' MOCK_PICKED="$TMP/pic.png" run 'handle_flip_h')
check "T5 调用 Yazi chooser" 'grep -q -- "--chooser-file=" "$MOCK_YAZI_LOG"'
check "T5b Yazi 起始目录为 \$HOME/Pictures" 'grep -q -- "^$HOME/Pictures " "$MOCK_YAZI_LOG"'
check "T5c CLI 收到选择的文件" 'grep -qx "flip h $TMP/pic.png" "$MOCK_TOOL_LOG"'
check "T5d 文件流成功通知" '[[ "$out" == "NOTIFY:normal|Media Transform|$MOCK_TOOL_OUT" ]]'
check "T5g 文件流成功后打开输出图片" 'wait_xopen "$MOCK_TOOL_OUT"'

reset_logs
out=$(MOCK_SUBMENU='Image file…' MOCK_YAZI_CANCEL=1 run 'handle_flip_h')
check "T5e Yazi 取消静默" '[[ -z "$out" ]] && [[ ! -s "$MOCK_TOOL_LOG" ]] && [[ ! -s "$MOCK_XOPEN_LOG" ]]'

reset_logs
mkdir -p "$TMP/home-nopics"
out=$(HOME="$TMP/home-nopics" MOCK_SUBMENU='Image file…' MOCK_PICKED="$TMP/pic2.png" run 'handle_flip_v')
check "T5f 无 Pictures 时从 HOME 起始" 'grep -q -- "^$TMP/home-nopics " "$MOCK_YAZI_LOG"'

# ---------------- T6 Yazi 回退 yad ----------------

reset_logs
out=$(MOCK_SUBMENU='Image file…' YAZI_CMD=/nonexistent/yazi MOCK_FILE="$TMP/yad.png" MOCK_YAD_CANCEL=0 run 'handle_flip_h')
check "T6 Yazi 不可用 → 回退 yad --file" 'grep -q -- "--file" "$MOCK_YAD_LOG"'
check "T6b yad 有图片过滤" 'grep -q -- "--file-filter=Images | \*.jpg \*.jpeg \*.png \*.webp" "$MOCK_YAD_LOG"'
check "T6c 回退后 CLI 收到 yad 选择" 'grep -qx "flip h $TMP/yad.png" "$MOCK_TOOL_LOG" && [[ "$out" == "NOTIFY:normal|Media Transform|$MOCK_TOOL_OUT" ]]'
wait_xopen "$MOCK_TOOL_OUT" || true

reset_logs
out=$(MOCK_SUBMENU='Image file…' TERMINAL=/nonexistent/term MOCK_YAD_CANCEL=1 run 'handle_flip_h')
check "T6d 终端不可用回退 yad" 'grep -q -- "--file" "$MOCK_YAD_LOG"'
check "T6e yad 取消静默" '[[ -z "$out" ]] && [[ ! -s "$MOCK_TOOL_LOG" ]] && [[ ! -s "$MOCK_XOPEN_LOG" ]]'

# ---------------- T7 CLI 失败 ----------------

reset_logs
out=$(MOCK_SUBMENU=Clipboard MOCK_TOOL_RC=1 MOCK_TOOL_ERR="magick failed: boom" run 'handle_flip_h')
check "T7 CLI 失败 → critical 带 stderr" '[[ "$out" == "NOTIFY:critical|Media Transform|magick failed: boom" ]]'
check "T7b 失败不通知 normal" '! grep -q "NOTIFY:normal" <<< "$out"'
check "T7c 失败不打开图片" '[[ ! -s "$MOCK_XOPEN_LOG" ]]'

# ---------------- T8 缺依赖 ----------------

reset_logs
out=$(MOCK_SUBMENU=Clipboard MAGICK_CMD=/nonexistent/magick run 'handle_flip_h')
check "T8 缺 magick → critical 明确提示" '[[ "$out" == NOTIFY:critical\|*magick* ]] && [[ ! -s "$MOCK_TOOL_LOG" ]] && [[ ! -s "$MOCK_XOPEN_LOG" ]]'

reset_logs
out=$(MOCK_SUBMENU=Clipboard MEDIA_TRANSFORM_TOOL=/nonexistent/tool run 'handle_flip_h')
check "T8b 缺 CLI → critical 明确提示" '[[ "$out" == NOTIFY:critical\|*tool* ]] && [[ ! -s "$MOCK_TOOL_LOG" ]] && [[ ! -s "$MOCK_XOPEN_LOG" ]]'

# ---------------- T9 剪贴板非图片 → 跳过来源菜单直接文件选择 ----------------

reset_logs
out=$(MOCK_CLIPBOARD_TARGETS='text/plain; charset=UTF-8' MOCK_SUBMENU=Clipboard MOCK_PICKED="$TMP/direct.png" run 'handle_flip_h')
check "T9 剪贴板非图片 → 不弹来源子菜单" '[[ ! -s "$MOCK_SUBMENU_LOG" ]]'
check "T9b 直接进文件选择并应用" 'grep -qx "flip h $TMP/direct.png" "$MOCK_TOOL_LOG" && [[ "$out" == "NOTIFY:normal|Media Transform|$MOCK_TOOL_OUT" ]]'
wait_xopen "$MOCK_TOOL_OUT" || true

reset_logs
out=$(MOCK_CLIPBOARD_TARGETS='' MOCK_SUBMENU=Clipboard MOCK_PICKED="$TMP/direct2.png" run 'handle_flip_v')
check "T9c 空剪贴板直接进文件选择" '[[ ! -s "$MOCK_SUBMENU_LOG" ]] && grep -qx "flip v $TMP/direct2.png" "$MOCK_TOOL_LOG"'
wait_xopen "$MOCK_TOOL_OUT" || true

reset_logs
out=$(XCLIP=/nonexistent/xclip MOCK_SUBMENU=Clipboard MOCK_PICKED="$TMP/direct3.png" run 'handle_rot180')
check "T9d xclip 不可用直接进文件选择" '[[ ! -s "$MOCK_SUBMENU_LOG" ]] && grep -qx "rotate 180 $TMP/direct3.png" "$MOCK_TOOL_LOG"'
wait_xopen "$MOCK_TOOL_OUT" || true

reset_logs
out=$(MOCK_CLIPBOARD_TARGETS='text/plain' MOCK_SUBMENU=Clipboard MOCK_YAZI_CANCEL=1 run 'handle_flip_h')
check "T9e 直接文件选择取消静默" '[[ -z "$out" ]] && [[ ! -s "$MOCK_TOOL_LOG" ]] && [[ ! -s "$MOCK_SUBMENU_LOG" ]] && [[ ! -s "$MOCK_XOPEN_LOG" ]]'

printf '\n%d passed, %d failed\n' "$pass" "$fail"
((fail == 0))
