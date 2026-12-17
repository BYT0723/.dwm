#!/usr/bin/env bash

ROFI_DIR="$(dirname "$(dirname "$0")")"
WORK_DIR="$(dirname "$ROFI_DIR")"

MODULE_THEME="$ROFI_DIR/applets/type-1/style-2.rasi"
MODULE_NAME="OCR"
MODULE_MESG="recognize text from image"

source "$(dirname "$0")"/util.sh
source "$(dirname "$0")"/lib-module.sh
source "$WORK_DIR/utils/notify.sh"

OCR_TOOL="${OCR_TOOL:-$WORK_DIR/tools/ocr.sh}"
YAD="${YAD:-yad}"
XCLIP="${XCLIP:-xclip}"
MAIM="${MAIM:-maim}"

_notify() { system-notify "${1:-normal}" "OCR" "$2"; }

module_parse <<'MODULES'
clipboard|󰆒|Clipboard|
select|󰩭|Screen selection|
MODULES

_copy_text() {
    command -v "$XCLIP" >/dev/null 2>&1 || {
        _notify normal "xclip not installed."
        return 0
    }
    printf '%s' "$1" | "$XCLIP" -selection clipboard 2>/dev/null && _notify low "Copied to clipboard"
}

_show_text() {
    local text="$1" rc
    if ! command -v "$YAD" >/dev/null 2>&1; then
        _copy_text "$text"
        return 0
    fi
    printf '%s' "$text" | "$YAD" --text-info --title="OCR" --width=560 --height=320 --wrap \
        --button="Copy text:2" --button="Close:1"
    rc=$?
    ((rc == 2)) && _copy_text "$text"
    return 0
}

_run_ocr() {
    if [[ ! -f "$OCR_TOOL" || ! -x "$OCR_TOOL" ]]; then
        _notify critical "OCR CLI not found: $OCR_TOOL"
        return 1
    fi
    local err out rc msg
    err=$(mktemp) || return 1
    out=$("$OCR_TOOL" "$@" 2>"$err")
    rc=$?
    msg=$(<"$err")
    rm -f "$err"
    if ((rc == 2)); then
        info-notify normal "OCR" "${msg:-No input image.}"
        return 0
    fi
    if ((rc != 0)); then
        _notify critical "${msg:-OCR failed}"
        return 1
    fi
    if [[ -z "${out//[[:space:]]/}" ]]; then
        info-notify normal "OCR" "No text recognized."
        return 0
    fi
    _show_text "$out"
}

handle_clipboard() {
    _run_ocr --clipboard
}

handle_select() {
    command -v "$MAIM" >/dev/null 2>&1 || {
        _notify critical "maim not found."
        return 1
    }
    local tmp rc
    tmp=$(mktemp --suffix=.png) || return 1
    if ! "$MAIM" -s "$tmp" 2>/dev/null || [[ ! -s "$tmp" ]]; then
        rm -f "$tmp"
        return 0
    fi
    _run_ocr "$tmp"
    rc=$?
    rm -f "$tmp"
    return $rc
}

_clipboard_has_image() {
    command -v "$XCLIP" >/dev/null 2>&1 || return 1
    timeout 2 "$XCLIP" -selection clipboard -o -t TARGETS 2>/dev/null | grep -q '^image/'
}

_run_entry() {
    if _clipboard_has_image; then module_loop; else handle_select; fi
}

[[ "${OCR_NO_DISPATCH:-}" == 1 ]] || _run_entry
