#!/usr/bin/env bash
# tools/qrcode.sh — QR Code 生成/解码 CLI
#
# Usage:
#   qrcode.sh generate           # stdin 文本 → stdout PNG 路径
#   qrcode.sh scan <image>       # stdout 解码文本
#   qrcode.sh scan-clipboard     # 剪贴板图片 → stdout 解码文本
#   qrcode.sh clip-kind          # 剪贴板类型: text | image | empty
#   qrcode.sh clip-text          # 剪贴板文本 (无文本非 0)
#   qrcode.sh dir                # 输出目录 (mkdir -p)
#
# Env:
#   QRCODE_DIR     输出目录 (默认 ~/Pictures/QR)
#   QRCODE_ECC     纠错等级 L|M|Q|H (默认 M)
#   QRCODE_SCALE   模块像素 (默认 8)
#   QRCODE_MARGIN  静区模块数 (默认 4)
#
# 依赖: qrencode, zbarimg, xclip (仅剪贴板相关子命令), coreutils

set -uo pipefail

QRCODE_CMD="${QRCODE_CMD:-qrencode}"
ZBAR_CMD="${ZBAR_CMD:-zbarimg}"
XCLIP_CMD="${XCLIP_CMD:-xclip}"

_tmp=""
_cleanup() { [[ -n "$_tmp" ]] && rm -f "$_tmp"; }
trap _cleanup EXIT

qrcode_dir() {
    local d="${QRCODE_DIR:-$HOME/Pictures/QR}"
    mkdir -p "$d" 2>/dev/null || {
        printf 'Cannot create output directory: %s\n' "$d" >&2
        return 1
    }
    printf '%s\n' "$d"
}

_clip_targets() {
    command -v "$XCLIP_CMD" >/dev/null 2>&1 || return 1
    timeout 2 "$XCLIP_CMD" -selection clipboard -o -t TARGETS 2>/dev/null
}

clip_kind() {
    local targets
    targets=$(_clip_targets) || {
        printf 'empty\n'
        return 0
    }
    if grep -qiE '^image/' <<<"$targets"; then
        printf 'image\n'
    elif grep -qE '^(UTF8_STRING|STRING|TEXT|text/plain)' <<<"$targets"; then
        printf 'text\n'
    else
        printf 'empty\n'
    fi
}

clip_text() {
    command -v "$XCLIP_CMD" >/dev/null 2>&1 || return 1
    local text
    text=$(timeout 2 "$XCLIP_CMD" -selection clipboard -o 2>/dev/null) || return 1
    [[ -n "$text" ]] || return 1
    printf '%s' "$text"
}

generate() {
    command -v "$QRCODE_CMD" >/dev/null 2>&1 || {
        printf 'qrencode not installed\n' >&2
        return 1
    }

    local text
    text=$(cat) || return 1
    [[ -n "${text//[[:space:]]/}" ]] || {
        printf 'No input data.\n' >&2
        return 1
    }

    local ecc="${QRCODE_ECC:-M}" scale="${QRCODE_SCALE:-8}" margin="${QRCODE_MARGIN:-4}"
    [[ "$ecc" =~ ^[LMQH]$ ]] || ecc=M
    [[ "$scale" =~ ^[1-9][0-9]*$ ]] || scale=8
    [[ "$margin" =~ ^[0-9]+$ ]] || margin=4

    local dir sum png
    dir=$(qrcode_dir) || return 1
    sum=$(printf '%s' "$text" | cksum | cut -d' ' -f1)
    png="$dir/qr-$(date +%Y%m%d-%H%M%S)-$sum.png"
    if [[ -f "$png" ]]; then
        printf '%s\n' "$png"
        return 0
    fi

    _tmp=$(mktemp "$dir/.qr-XXXXXX") || return 1
    printf '%s' "$text" | "$QRCODE_CMD" -8 -l "$ecc" -s "$scale" -m "$margin" -t PNG -o "$_tmp" || return 1
    chmod 0644 "$_tmp" 2>/dev/null
    mv -f "$_tmp" "$png" || return 1
    _tmp=""
    printf '%s\n' "$png"
}

scan() {
    local img="${1:-}"
    [[ -n "$img" ]] || {
        printf 'Usage: %s scan <image>\n' "$0" >&2
        return 1
    }
    [[ -f "$img" ]] || {
        printf 'No such file: %s\n' "$img" >&2
        return 1
    }
    command -v "$ZBAR_CMD" >/dev/null 2>&1 || {
        printf 'zbarimg not installed\n' >&2
        return 1
    }

    local out
    out=$("$ZBAR_CMD" -q --raw --oneshot "$img" 2>/dev/null) || {
        printf 'No QR code found.\n' >&2
        return 1
    }
    [[ -n "$out" ]] || return 1
    printf '%s\n' "$(_recover_utf8 "$out")"
}

# zbar 对 QR byte 模式没有 ECI 时会按 ISO-8859-1 解释 (部分中文会被解成 "ä½ å¥½");
# 还原成原始字节后若能按 UTF-8 校验通过, 则采用还原结果.
_recover_utf8() {
    local out="$1" bytes
    bytes=$(printf '%s' "$out" | iconv -f UTF-8 -t ISO-8859-1 2>/dev/null) || {
        printf '%s' "$out"
        return
    }
    if printf '%s' "$bytes" | iconv -f UTF-8 -t UTF-8 >/dev/null 2>&1; then
        printf '%s' "$bytes"
    else
        printf '%s' "$out"
    fi
}

scan_clipboard() {
    local kind
    kind=$(clip_kind)
    [[ "$kind" == image ]] || {
        printf 'No image in clipboard.\n' >&2
        return 2
    }

    local targets mime suffix img out rc
    targets=$(_clip_targets) || return 2
    mime=$(grep -oiE '^image/(png|jpeg|jpg|bmp|webp)' <<<"$targets" | head -1 | tr '[:upper:]' '[:lower:]')
    [[ -n "$mime" ]] || return 2
    case "$mime" in
    image/png) suffix=png ;;
    *) suffix=jpg ;;
    esac

    img=$(mktemp --suffix=".$suffix") || return 1
    _tmp="$img"
    timeout 5 "$XCLIP_CMD" -selection clipboard -o -t "$mime" >"$img" 2>/dev/null || return 1
    [[ -s "$img" ]] || return 1

    out=$(scan "$img")
    rc=$?
    rm -f "$img"
    _tmp=""
    ((rc == 0)) || return 1
    printf '%s\n' "$out"
}

case "${1:-}" in
generate) generate ;;
scan)
    shift
    scan "${1:-}"
    ;;
scan-clipboard) scan_clipboard ;;
clip-kind) clip_kind ;;
clip-text) clip_text ;;
dir) qrcode_dir ;;
*)
    printf 'Usage: %s {generate|scan <image>|scan-clipboard|clip-kind|clip-text|dir}\n' "$0" >&2
    exit 1
    ;;
esac
