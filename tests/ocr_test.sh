#!/usr/bin/env bash
# tools/ocr.sh 回归测试
#   A. 文件输入: tesseract 参数/语言/输出/失败/缺失/非法输入/空结果
#   B. 剪贴板输入: PNG/JPEG 回退/无图 rc2/空图/缺 xclip/目标读取失败/临时文件清理
#
# 运行: bash tests/ocr_test.sh

set -uo pipefail

DWM=${DWM:-"$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"}
TOOL="$DWM/tools/ocr.sh"

fail=0
pass=0

ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$1"; }
no() { fail=$((fail + 1)); printf '  FAIL %s\n' "$1"; }
check() { if eval "$2"; then ok "$1"; else no "$1"; fi; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# 捕获一次运行: OUT/RC/ERR
capture() {
    OUT=$("$@" 2>"$TMP/last_err")
    RC=$?
    ERR=$(<"$TMP/last_err")
}

mkdir -p "$TMP/bin"

# mock tesseract: 记录参数, 输出 MOCK_OCR_TEXT, 可设 MOCK_OCR_RC / MOCK_OCR_ERR
cat > "$TMP/bin/tesseract" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$MOCK_TESS_LOG"
[[ -n "${MOCK_OCR_ERR:-}" ]] && printf '%s\n' "$MOCK_OCR_ERR" >&2
if [[ -n "${MOCK_OCR_RC:-}" ]]; then exit "$MOCK_OCR_RC"; fi
printf '%s' "${MOCK_OCR_TEXT:-}"
EOF
chmod +x "$TMP/bin/tesseract"

# mock magick: 记录参数并把输出文件写成非空, 可设 MOCK_MAGICK_RC
cat > "$TMP/bin/magick" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$MOCK_MAGICK_LOG"
if [[ -n "${MOCK_MAGICK_RC:-}" ]]; then exit "$MOCK_MAGICK_RC"; fi
printf 'preprocessed' > "${!#}"
EOF
chmod +x "$TMP/bin/magick"

# mock rapidocr: 记录参数, stderr 输出 Python repr 结果, 可设 MOCK_RAPID_RC
cat > "$TMP/bin/rapidocr" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$MOCK_RAPID_LOG"
if [[ -n "${MOCK_RAPID_RC:-}" ]]; then exit "$MOCK_RAPID_RC"; fi
printf '2026-12-17 00:00:00,000 - RapidOCR - INFO: %s\n' "${MOCK_RAPID_OUT:-[]}" >&2
EOF
chmod +x "$TMP/bin/rapidocr"

# mock xclip: TARGETS / image/* 读取
cat > "$TMP/bin/xclip" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$MOCK_XCLIP_LOG"
last="${!#}"
if [[ "$last" == "TARGETS" ]]; then
    [[ -f "${MOCK_TARGETS_FILE:-}" ]] || exit 1
    cat "$MOCK_TARGETS_FILE"
elif [[ "$last" == image/* ]]; then
    printf '%s\n' "$last" >> "$MOCK_CLIP_MIME_LOG"
    [[ -f "${MOCK_IMAGE_FILE:-}" ]] || exit 1
    cat "$MOCK_IMAGE_FILE"
else
    exit 1
fi
EOF
chmod +x "$TMP/bin/xclip"

export TESSERACT_CMD="$TMP/bin/tesseract"
export XCLIP_CMD="$TMP/bin/xclip"
export MAGICK_CMD="$TMP/bin/magick"
export RAPIDOCR_CMD="$TMP/missing-rapidocr"
export MOCK_TESS_LOG="$TMP/tess.log"
export MOCK_RAPID_LOG="$TMP/rapid.log"
export MOCK_XCLIP_LOG="$TMP/xclip.log"
export MOCK_MAGICK_LOG="$TMP/magick.log"
export MOCK_CLIP_MIME_LOG="$TMP/mime.log"

reset_logs() {
    : > "$MOCK_TESS_LOG"
    : > "$MOCK_RAPID_LOG"
    : > "$MOCK_XCLIP_LOG"
    : > "$MOCK_MAGICK_LOG"
    : > "$MOCK_CLIP_MIME_LOG"
}

IMG="$TMP/sample.png"
printf 'fake-png' > "$IMG"

# ================ A: 文件输入 ================
printf '\n[A] 文件输入\n'

reset_logs
capture env MOCK_OCR_TEXT="Hello OCR" bash "$TOOL" "$IMG"
check "A1 rc=0" '[[ $RC -eq 0 ]]'
check "A2 stdout 为识别文本" '[[ "$OUT" == "Hello OCR" ]]'
a3_in=$(awk '{print $1}' "$MOCK_TESS_LOG")
check "A3 tesseract 参数 (stdout -l chi_sim+eng 保留词距)" '[[ "$(cut -d" " -f2- "$MOCK_TESS_LOG")" == "stdout -l chi_sim+eng -c preserve_interword_spaces=1" ]]'
check "A3b magick 预处理 (反色/灰度/1.5x/锐化/白边)" '[[ "$(<"$MOCK_MAGICK_LOG")" == "$IMG -alpha remove -alpha off -colorspace Gray -negate -resize 150% -level 15%,85% -sharpen 0x1 -bordercolor white -border 20 "* ]]'
check "A3c tesseract 输入为预处理临时文件" '[[ "$a3_in" != "$IMG" ]] && [[ "$a3_in" == *.png ]]'
check "A3d 预处理临时文件已清理" '[[ ! -e "$a3_in" ]]'

reset_logs
capture env OCR_LANG=eng MOCK_OCR_TEXT="Hi" bash "$TOOL" "$IMG"
check "A4 OCR_LANG 覆盖语言" '[[ "$(cut -d" " -f2- "$MOCK_TESS_LOG")" == "stdout -l eng -c preserve_interword_spaces=1" ]]'

reset_logs
capture bash "$TOOL" "$TMP/nope.png"
check "A5 文件不存在 rc=1" '[[ $RC -eq 1 ]]'
check "A5b 文件不存在 stderr 提示" '[[ -n "$ERR" ]]'
check "A5c 不调用 tesseract" '[[ ! -s "$MOCK_TESS_LOG" ]]'

reset_logs
capture bash "$TOOL" "$TMP"
check "A6 目录输入 rc=1" '[[ $RC -eq 1 ]]'
check "A6b 目录输入 stderr 提示" '[[ -n "$ERR" ]]'

capture bash "$TOOL"
check "A7 无参数 rc=2" '[[ $RC -eq 2 ]]'
capture bash "$TOOL" --bogus
check "A7b 未知选项 rc=2" '[[ $RC -eq 2 ]]'

capture env TESSERACT_CMD="$TMP/missing-tesseract" bash "$TOOL" "$IMG"
check "A8 缺 tesseract rc=1" '[[ $RC -eq 1 ]]'
check "A8b stderr 含 tesseract" '[[ "$ERR" == *tesseract* ]]'

capture env MOCK_OCR_RC=1 MOCK_OCR_ERR="Error opening data file" bash "$TOOL" "$IMG"
check "A9 tesseract 失败 rc=1" '[[ $RC -eq 1 ]]'
check "A9b stderr 透传 tesseract 错误" '[[ "$ERR" == *"Error opening data file"* ]]'

capture env MOCK_OCR_TEXT="" bash "$TOOL" "$IMG"
check "A10 空输出 rc=0" '[[ $RC -eq 0 ]] && [[ -z "$OUT" ]]'

# ================ B: 剪贴板输入 ================
printf '\n[B] 剪贴板输入\n'

printf 'fake-image-data' > "$TMP/imgdata"

reset_logs
printf 'image/png\nimage/jpeg\n' > "$TMP/targets"
capture env MOCK_TARGETS_FILE="$TMP/targets" MOCK_IMAGE_FILE="$TMP/imgdata" MOCK_OCR_TEXT="clip text" bash "$TOOL" --clipboard
check "B1 rc=0" '[[ $RC -eq 0 ]]'
check "B1b stdout" '[[ "$OUT" == "clip text" ]]'
check "B1c 优先 image/png" '[[ "$(<"$MOCK_CLIP_MIME_LOG")" == "image/png" ]]'
b1_raw=$(awk '{print $1}' "$MOCK_MAGICK_LOG")
b1_prep=$(awk '{print $1}' "$MOCK_TESS_LOG")
check "B1d 剪贴板临时文件后缀 .png" '[[ "$b1_raw" =~ \.png$ ]]'
check "B1e 临时文件已清理 (原始/预处理)" '[[ -n "$b1_raw" && ! -e "$b1_raw" && -n "$b1_prep" && ! -e "$b1_prep" ]]'

reset_logs
printf 'image/jpeg\ntext/plain\n' > "$TMP/targets"
capture env MOCK_TARGETS_FILE="$TMP/targets" MOCK_IMAGE_FILE="$TMP/imgdata" MOCK_OCR_TEXT="jpeg text" bash "$TOOL" --clipboard
check "B2 rc=0" '[[ $RC -eq 0 ]] && [[ "$OUT" == "jpeg text" ]]'
check "B2b 回退 image/jpeg" '[[ "$(<"$MOCK_CLIP_MIME_LOG")" == "image/jpeg" ]]'
b2_raw=$(awk '{print $1}' "$MOCK_MAGICK_LOG")
b2_prep=$(awk '{print $1}' "$MOCK_TESS_LOG")
check "B2c 剪贴板临时文件后缀 .jpg" '[[ "$b2_raw" =~ \.jpg$ ]]'
check "B2d 临时文件已清理 (原始/预处理)" '[[ ! -e "$b2_raw" && ! -e "$b2_prep" ]]'

reset_logs
printf 'text/plain\nUTF8_STRING\n' > "$TMP/targets"
capture env MOCK_TARGETS_FILE="$TMP/targets" bash "$TOOL" --clipboard
check "B3 无图 rc=2" '[[ $RC -eq 2 ]]'
check "B3b stderr 提示无图片" '[[ "$ERR" == *"no image"* || "$ERR" == *"No image"* ]]'
check "B3c 不调用 tesseract" '[[ ! -s "$MOCK_TESS_LOG" ]]'

capture env XCLIP_CMD="$TMP/missing-xclip" bash "$TOOL" --clipboard
check "B4 缺 xclip rc=1" '[[ $RC -eq 1 ]]'
check "B4b stderr 含 xclip" '[[ "$ERR" == *xclip* ]]'

reset_logs
printf 'image/png\n' > "$TMP/targets"
capture env MOCK_TARGETS_FILE="$TMP/targets" MOCK_IMAGE_FILE="$TMP/empty" bash "$TOOL" --clipboard
check "B5 空图片数据 rc=1" '[[ $RC -eq 1 ]]'
check "B5b stderr 提示" '[[ -n "$ERR" ]]'
check "B5c 不调用 tesseract" '[[ ! -s "$MOCK_TESS_LOG" ]]'

reset_logs
capture env MOCK_TARGETS_FILE="$TMP/missing-targets" bash "$TOOL" --clipboard
check "B6 读取 TARGETS 失败 rc=1" '[[ $RC -eq 1 ]]'

# ================ C: magick 回退 ================
printf '\n[C] magick 回退\n'

reset_logs
capture env MAGICK_CMD="$TMP/missing-magick" MOCK_OCR_TEXT="raw text" bash "$TOOL" "$IMG"
check "C1 缺 magick 仍成功 rc=0" '[[ $RC -eq 0 ]] && [[ "$OUT" == "raw text" ]]'
check "C1b 缺 magick 直接识别原图" '[[ "$(<"$MOCK_TESS_LOG")" == "$IMG stdout -l chi_sim+eng -c preserve_interword_spaces=1" ]]'

reset_logs
capture env MOCK_MAGICK_RC=1 MOCK_OCR_TEXT="fallback text" bash "$TOOL" "$IMG"
check "C2 magick 失败回退原图 rc=0" '[[ $RC -eq 0 ]] && [[ "$OUT" == "fallback text" ]]'
check "C2b tesseract 收到原图" '[[ "$(<"$MOCK_TESS_LOG")" == "$IMG stdout -l chi_sim+eng -c preserve_interword_spaces=1" ]]'
c2_out=$(awk '{print $NF}' "$MOCK_MAGICK_LOG")
check "C2c 失败预处理临时文件已清理" '[[ -n "$c2_out" && ! -e "$c2_out" ]]'

# ================ D: rapidocr 优先 ================
printf '\n[D] rapidocr 优先\n'

reset_logs
capture env RAPIDOCR_CMD="$TMP/bin/rapidocr" MOCK_RAPID_OUT="[[[[0.0, 0.0], [1.0, 0.0], [1.0, 1.0], [0.0, 1.0]], '还是会寂寞', 0.99]]" bash "$TOOL" "$IMG"
check "D1 rapidocr rc=0 且输出文本" '[[ $RC -eq 0 && "$OUT" == "还是会寂寞" ]]'
check "D1b rapidocr 收到 -img 原图" '[[ "$(<"$MOCK_RAPID_LOG")" == "-img $IMG" ]]'
check "D1c 不回退 tesseract/magick" '[[ ! -s "$MOCK_TESS_LOG" && ! -s "$MOCK_MAGICK_LOG" ]]'

reset_logs
capture env RAPIDOCR_CMD="$TMP/bin/rapidocr" MOCK_RAPID_OUT="[[[[0, 0], [1, 0], [1, 1], [0, 1]], 'line1', 0.9], [[[0, 0], [1, 0], [1, 1], [0, 1]], 'line2', 0.9]]" bash "$TOOL" "$IMG"
check "D2 多框按行拼接输出" '[[ "$OUT" == "$(printf "line1\nline2")" ]]'

reset_logs
capture env RAPIDOCR_CMD="$TMP/bin/rapidocr" MOCK_RAPID_RC=1 bash "$TOOL" "$IMG"
check "D3 rapidocr 失败 rc=1" '[[ $RC -eq 1 ]]'
check "D3b stderr 含 rapidocr" '[[ "$ERR" == *rapidocr* ]]'
check "D3c 失败不回退 tesseract" '[[ ! -s "$MOCK_TESS_LOG" ]]'

reset_logs
printf 'image/png\n' > "$TMP/targets"
capture env RAPIDOCR_CMD="$TMP/bin/rapidocr" MOCK_TARGETS_FILE="$TMP/targets" MOCK_IMAGE_FILE="$TMP/imgdata" MOCK_RAPID_OUT="[[[[0, 0], [1, 0], [1, 1], [0, 1]], 'clip via rapid', 0.9]]" bash "$TOOL" --clipboard
check "D4 剪贴板走 rapidocr rc=0" '[[ $RC -eq 0 && "$OUT" == "clip via rapid" ]]'
d4_img=$(sed 's/^-img //' "$MOCK_RAPID_LOG")
check "D4b rapidocr 收到剪贴板临时文件且已清理" '[[ "$d4_img" =~ \.png$ && ! -e "$d4_img" ]]'

# ================ E: rapidocr 路径兜底 ================
printf '\n[E] rapidocr 路径兜底\n'

mkdir -p "$TMP/home/.local/bin"
cp "$TMP/bin/rapidocr" "$TMP/home/.local/bin/rapidocr_onnxruntime"
reset_logs
capture env -u RAPIDOCR_CMD HOME="$TMP/home" PATH="/usr/bin:/bin" MOCK_RAPID_OUT="[[[[0, 0], [1, 0], [1, 1], [0, 1]], 'fallback path', 0.9]]" bash "$TOOL" "$IMG"
check "E1 PATH 无 rapidocr 时用 ~/.local/bin 兜底 (rc=0)" '[[ $RC -eq 0 && "$OUT" == "fallback path" ]]'
check "E1b 兜底命令收到 -img 原图" '[[ "$(<"$MOCK_RAPID_LOG")" == "-img $IMG" ]]'

printf '\n%d passed, %d failed\n' "$pass" "$fail"
((fail == 0))
