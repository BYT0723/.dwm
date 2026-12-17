#!/usr/bin/env bash
# media-transform.sh — 非破坏性图片方向变换 (flip/rotate)
# 用法: media-transform.sh <flip h|flip v|rotate 90|rotate 180|rotate 270> <file|--clipboard>
# 旋转角度为顺时针。成功时 stdout 只输出最终绝对路径。

set -uo pipefail

MAGICK_CMD="${MAGICK_CMD:-magick}"
XCLIP_CMD="${XCLIP_CMD:-xclip}"

OP_SUFFIX=""
_op_args=()
_tmp_files=()
OUT_PATH=""

_cleanup() {
    local f
    for f in "${_tmp_files[@]:-}"; do
        [[ -n "$f" ]] && rm -f -- "$f"
    done
}
trap _cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

die() {
    printf 'media-transform: %s\n' "$*" >&2
    exit 1
}

usage() {
    printf 'Usage: %s <flip h|flip v|rotate 90|rotate 180|rotate 270> <file|--clipboard>\n' "${0##*/}" >&2
    exit 2
}

# 在目标目录中选择未占用的最终路径 (永不覆盖)
choose_output() {
    local dir=$1 base=$2 ext=$3
    local n=1 cand="$dir/$base.$ext"
    while [[ -e "$cand" || -L "$cand" ]]; do
        n=$((n + 1))
        cand="$dir/$base-$n.$ext"
    done
    OUT_PATH="$cand"
}

# magick 处理 + 目标目录内临时文件 + 原子 rename
process_image() {
    local src=$1 out=$2 ext_lower=$3
    local out_dir=${out%/*}
    local tmp err rc
    tmp=$(mktemp --suffix=".$ext_lower" "$out_dir/.media-transform.XXXXXX" 2>/dev/null) ||
        die "cannot create temp file in $out_dir"
    _tmp_files+=("$tmp")

    local -a args=("$src" -auto-orient "${_op_args[@]}")
    case "$ext_lower" in
        jpg|jpeg) args+=(-quality 100) ;;
        webp) args+=(-define webp:lossless=true) ;;
    esac
    args+=("$tmp")

    err=$("$MAGICK_CMD" "${args[@]}" 2>&1 >/dev/null)
    rc=$?
    if [[ $rc -ne 0 ]]; then
        printf 'media-transform: magick failed: %s\n' "${err:-exit $rc}" >&2
        return 1
    fi
    if [[ ! -s "$tmp" ]]; then
        printf 'media-transform: magick produced empty output\n' >&2
        return 1
    fi
    if ! err=$(mv -- "$tmp" "$out" 2>&1); then
        printf 'media-transform: cannot move output into place: %s\n' "$err" >&2
        return 1
    fi
    return 0
}

# 文件输入: 校验 + 命名 + 处理，成功输出绝对路径
file_flow() {
    local input=$1
    [[ -e "$input" ]] || die "input not found: $input"
    [[ -f "$input" ]] || die "input is not a regular file: $input"

    local base=${input##*/}
    [[ "$base" == *.* ]] || die "unsupported file type (expected jpg/jpeg/png/webp): $input"
    local ext=${base##*.}
    local stem=${base%.*}
    [[ -n "$stem" ]] || die "unsupported file type (expected jpg/jpeg/png/webp): $input"
    case "${ext,,}" in
        jpg|jpeg|png|webp) ;;
        *) die "unsupported file type (expected jpg/jpeg/png/webp): $input" ;;
    esac

    local dir
    dir=$(CDPATH= cd -- "$(dirname -- "$input")" && pwd -P) || die "cannot resolve input directory: $input"
    choose_output "$dir" "${stem}-${OP_SUFFIX}" "$ext"
    local out=$OUT_PATH

    process_image "$input" "$out" "${ext,,}" || exit 1
    printf '%s\n' "$out"
}

clipboard_flow() {
    command -v "$XCLIP_CMD" >/dev/null 2>&1 || die "xclip not found: $XCLIP_CMD"

    local targets
    if ! targets=$(timeout 2 "$XCLIP_CMD" -selection clipboard -o -t TARGETS 2>/dev/null); then
        die "cannot read clipboard targets"
    fi

    local mime="" line
    while IFS= read -r line; do
        line=${line%$'\r'}
        [[ -z "$line" ]] && continue
        if [[ "$line" == "image/png" ]]; then
            mime="image/png"
            break
        fi
        [[ -z "$mime" && "$line" == image/* ]] && mime="$line"
    done <<< "$targets"

    if [[ -n "$mime" ]]; then
        local raw
        raw=$(mktemp "${TMPDIR:-/tmp}/media-transform.XXXXXX" 2>/dev/null) || die "cannot create temp file"
        _tmp_files+=("$raw")
        if ! timeout 2 "$XCLIP_CMD" -selection clipboard -o -t "$mime" > "$raw" 2>/dev/null; then
            die "failed to read clipboard image ($mime)"
        fi
        [[ -s "$raw" ]] || die "clipboard image is empty"

        local out_dir="${MEDIA_TRANSFORM_CLIP_DIR:-$HOME/Pictures}"
        mkdir -p -- "$out_dir" 2>/dev/null || die "cannot create output directory: $out_dir"
        out_dir=$(CDPATH= cd -- "$out_dir" && pwd -P) || die "cannot resolve output directory: $out_dir"

        local ts
        ts=$(date +%Y%m%d-%H%M%S)
        choose_output "$out_dir" "clip-${ts}-${OP_SUFFIX}" "png"
        local out=$OUT_PATH
        process_image "$raw" "$out" "png" || exit 1
        printf '%s\n' "$out"
        return 0
    fi

    local text
    if ! text=$(timeout 2 "$XCLIP_CMD" -selection clipboard -o 2>/dev/null); then
        die "clipboard is empty or contains no readable content"
    fi
    text="${text#"${text%%[![:space:]]*}"}"
    text="${text%"${text##*[![:space:]]}"}"
    if [[ -z "$text" ]]; then
        die "clipboard does not contain an image or existing file path"
    fi
    if [[ "$text" == *$'\n'* || "$text" == *$'\r'* ]]; then
        die "clipboard text is not a single file path"
    fi
    file_flow "$text"
}

main() {
    [[ $# -eq 3 ]] || usage
    local op=$1 arg=$2 input=$3

    case "$op" in
        flip)
            case "$arg" in
                h) OP_SUFFIX="flip-h"; _op_args=(-flop) ;;
                v) OP_SUFFIX="flip-v"; _op_args=(-flip) ;;
                *) usage ;;
            esac
            ;;
        rotate)
            case "$arg" in
                90|180|270)
                    OP_SUFFIX="rot$arg"; _op_args=(-rotate "$arg")
                    ;;
                *) usage ;;
            esac
            ;;
        *) usage ;;
    esac

    command -v "$MAGICK_CMD" >/dev/null 2>&1 || die "magick not found: $MAGICK_CMD"

    if [[ "$input" == "--clipboard" ]]; then
        clipboard_flow
    else
        file_flow "$input"
    fi
}

main "$@"
