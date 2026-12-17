#!/usr/bin/env bash
# tools/ocr.sh — OCR image text via RapidOCR (tesseract fallback)
# Usage:
#   ocr.sh <image>
#   ocr.sh --clipboard
# Env:
#   OCR_LANG       tesseract languages fallback (default: chi_sim+eng)
#   TESSERACT_CMD  tesseract executable (default: tesseract)
#   XCLIP_CMD      xclip executable used by --clipboard (default: xclip)
#   MAGICK_CMD     ImageMagick preprocess executable (default: magick)
#   RAPIDOCR_CMD   RapidOCR executable (default: rapidocr_onnxruntime, also ~/.local/bin)
# Exit: 0 ok, 1 failure, 2 usage / clipboard has no image

set -uo pipefail

TESSERACT_CMD="${TESSERACT_CMD:-tesseract}"
XCLIP_CMD="${XCLIP_CMD:-xclip}"
MAGICK_CMD="${MAGICK_CMD:-magick}"
if [[ -z "${RAPIDOCR_CMD:-}" ]]; then
    if command -v rapidocr_onnxruntime >/dev/null 2>&1; then
        RAPIDOCR_CMD="$(command -v rapidocr_onnxruntime)"
    elif [[ -x "$HOME/.local/bin/rapidocr_onnxruntime" ]]; then
        RAPIDOCR_CMD="$HOME/.local/bin/rapidocr_onnxruntime"
    else
        RAPIDOCR_CMD="rapidocr_onnxruntime"
    fi
fi
OCR_LANG="${OCR_LANG:-chi_sim+eng}"

_tmp_files=()
_cleanup() { rm -f "${_tmp_files[@]}"; }
trap _cleanup EXIT HUP INT TERM

die() { printf 'ocr: %s\n' "$1" >&2; exit 1; }

usage() {
    cat >&2 <<'EOF'
Usage: ocr.sh <image>
       ocr.sh --clipboard
EOF
    exit 2
}

ocr_image() {
    local img="$1" src="$1" prep raw parsed rc
    if command -v "$RAPIDOCR_CMD" >/dev/null 2>&1; then
        raw=$("$RAPIDOCR_CMD" -img "$img" 2>&1 >/dev/null)
        rc=$?
        if ((rc != 0)); then
            printf 'ocr: rapidocr failed: %s\n' "$img" >&2
            return 1
        fi
        parsed=$(printf '%s\n' "$raw" | python3 -c '
import ast, sys
out = []
for line in sys.stdin:
    marker = " - RapidOCR - INFO: "
    if marker not in line:
        continue
    try:
        data = ast.literal_eval(line.split(marker, 1)[1].strip())
    except Exception:
        sys.exit(1)
    for item in data or []:
        if len(item) >= 2:
            out.append(str(item[1]))
print("\n".join(out))
') || { printf 'ocr: rapidocr output parse failed: %s\n' "$img" >&2; return 1; }
        printf '%s\n' "$parsed"
        return 0
    fi
    command -v "$TESSERACT_CMD" >/dev/null 2>&1 || die "tesseract not found: $TESSERACT_CMD"
    # Fallback: small UI fonts confuse tesseract; normalize polarity, upscale and sharpen.
    if command -v "$MAGICK_CMD" >/dev/null 2>&1; then
        prep=$(mktemp --suffix=.png) || die "cannot create temp file"
        _tmp_files+=("$prep")
        if "$MAGICK_CMD" "$img" -alpha remove -alpha off -colorspace Gray -negate -resize 150% -level 15%,85% -sharpen 0x1 -bordercolor white -border 20 "$prep" 2>/dev/null && [[ -s "$prep" ]]; then
            src="$prep"
        fi
    fi
    "$TESSERACT_CMD" "$src" stdout -l "$OCR_LANG" -c preserve_interword_spaces=1 || { printf 'ocr: tesseract failed: %s\n' "$img" >&2; return 1; }
}

file_flow() {
    local input="$1"
    [[ -e "$input" ]] || die "input not found: $input"
    [[ -f "$input" ]] || die "input is not a regular file: $input"
    ocr_image "$input"
}

clipboard_flow() {
    command -v "$XCLIP_CMD" >/dev/null 2>&1 || die "xclip not found: $XCLIP_CMD"
    local targets mime="" line suffix raw
    targets=$(timeout 2 "$XCLIP_CMD" -selection clipboard -o -t TARGETS 2>/dev/null) || die "cannot read clipboard targets"
    while IFS= read -r line; do
        line=${line%$'\r'}
        [[ -z "$line" ]] && continue
        if [[ "$line" == "image/png" ]]; then
            mime=image/png
            break
        fi
        [[ -z "$mime" && "$line" == image/* ]] && mime="$line"
    done <<< "$targets"
    [[ -n "$mime" ]] || { printf 'ocr: clipboard contains no image\n' >&2; return 2; }
    suffix=png
    [[ "$mime" == image/png ]] || suffix=jpg
    raw=$(mktemp --suffix=".$suffix") || die "cannot create temp file"
    _tmp_files+=("$raw")
    timeout 5 "$XCLIP_CMD" -selection clipboard -o -t "$mime" >"$raw" 2>/dev/null || die "failed to read clipboard image ($mime)"
    [[ -s "$raw" ]] || die "clipboard image is empty"
    ocr_image "$raw"
}

case "${1:-}" in
    --clipboard) clipboard_flow ;;
    '' | -h | --help) usage ;;
    -*) usage ;;
    *) file_flow "$1" ;;
esac
