#!/usr/bin/env bash

ROFI_DIR="$(dirname "$(dirname "$0")")"
WORK_DIR="$(dirname "$ROFI_DIR")"

MODULE_THEME="$ROFI_DIR/applets/type-1/style-2.rasi"
MODULE_NAME="Media Transform"
MODULE_MESG="flip / rotate images non-destructively"

source "$(dirname "$0")"/util.sh
source "$(dirname "$0")"/lib-module.sh
source "$WORK_DIR/utils/notify.sh"

MEDIA_TRANSFORM_TOOL="${MEDIA_TRANSFORM_TOOL:-$WORK_DIR/tools/media-transform.sh}"
YAD="${YAD:-yad}"
YAZI_CMD="${YAZI_CMD:-yazi}"
XCLIP="${XCLIP:-xclip}"
XOPEN="${XOPEN:-xdg-open}"

_notify() { system-notify "${1:-normal}" "Media Transform" "$2"; }

# 操作入口 (无状态列)
module_parse <<'MODULES'
flip-h|󰋩|Flip Horizontal (mirror)|
flip-v|󰋪|Flip Vertical|
rot180|󰋭|Rotate 180°|
rot90|󰋭|Rotate 90° Clockwise|
rot270|󰋭|Rotate 270° Clockwise|
MODULES

_require_tools() {
    if ! command -v "${MAGICK_CMD:-magick}" >/dev/null 2>&1; then
        _notify critical "ImageMagick (magick) not found."
        return 1
    fi
    if [[ ! -f "$MEDIA_TRANSFORM_TOOL" || ! -x "$MEDIA_TRANSFORM_TOOL" ]]; then
        _notify critical "media-transform CLI not found: $MEDIA_TRANSFORM_TOOL"
        return 1
    fi
}

_apply() {
    local err out rc msg
    err=$(mktemp) || return 1
    out=$("$MEDIA_TRANSFORM_TOOL" "$@" 2>"$err")
    rc=$?
    if ((rc == 0)); then
        rm -f "$err"
        _notify normal "$out"
        [[ -n "$out" ]] && ("$XOPEN" "$out" >/dev/null 2>&1 &)
        return 0
    fi
    msg=$(<"$err")
    rm -f "$err"
    _notify critical "${msg:-media-transform failed}"
    return 1
}

_pick_file() {
    local start="$HOME/Pictures" tmp picked term_cmd="${TERMINAL:-kitty}"
    [[ -d "$start" ]] || start="$HOME"
    if command -v "${term_cmd%% *}" >/dev/null 2>&1 &&
        command -v "$YAZI_CMD" >/dev/null 2>&1; then
        tmp=$(mktemp) || return 1
        $term_cmd "$YAZI_CMD" "$start" --chooser-file="$tmp" 2>/dev/null
        picked=$(cat "$tmp" 2>/dev/null)
        rm -f "$tmp"
        printf '%s' "$picked"
        return 0
    fi
    if command -v "$YAD" >/dev/null 2>&1; then
        picked=$("$YAD" --file --title="Select image" --filename="$start/" \
            --file-filter="Images | *.jpg *.jpeg *.png *.webp" 2>/dev/null) || picked=""
        printf '%s' "$picked"
        return 0
    fi
    _notify critical "Yazi or yad not found for file selection."
    return 1
}

_clipboard_has_image() {
    command -v "$XCLIP" >/dev/null 2>&1 || return 1
    timeout 2 "$XCLIP" -selection clipboard -o -t TARGETS 2>/dev/null |
        grep '^image/' >/dev/null 2>&1
}

_choose_input() {
    local label="$1"
    shift
    _require_tools || return 1
    local source file
    if _clipboard_has_image; then
        source=$(printf '%s\n' 'Clipboard' 'Image file…' | module_sub_rofi "Media Transform" "$label" 2>/dev/null) || return 0
        case "$source" in
        Clipboard) _apply "$@" --clipboard; return ;;
        'Image file…') ;;
        *) return 0 ;;
        esac
    fi
    file=$(_pick_file) || return 0
    [[ -n "$file" ]] || return 0
    _apply "$@" "$file"
}

handle_flip_h() { _choose_input "Flip Horizontal (mirror)" flip h; }
handle_flip_v() { _choose_input "Flip Vertical" flip v; }
handle_rot180() { _choose_input "Rotate 180°" rotate 180; }
handle_rot90() { _choose_input "Rotate 90° Clockwise" rotate 90; }
handle_rot270() { _choose_input "Rotate 270° Clockwise" rotate 270; }

[[ "${MEDIA_TRANSFORM_NO_DISPATCH:-}" == 1 ]] || module_loop
