#!/usr/bin/env bash
# tools/media-transform.sh 回归测试
#   A. 五种操作真实 magick 往返 + 非对称像素方向 (90/270 顺时针)
#   B. 命名/扩展名保持/碰撞递增/不覆盖/相对路径绝对输出
#   C. 参数与输入校验 (缺失/目录/无扩展名/不支持格式/非法操作)
#   D. 原子性: magick 失败清理临时文件、无部分输出
#   E. magick 参数: -auto-orient 顺序、JPEG quality 100、WebP lossless
#   F. 剪贴板图片: 输出 PNG、命名、碰撞、env 覆盖目录、默认 ~/Pictures
#   G. 剪贴板文本路径 (trim) 与无效/空剪贴板
#
# 运行: bash tests/media-transform_test.sh

set -uo pipefail

DWM=${DWM:-"$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"}
TOOL="$DWM/tools/media-transform.sh"
MAGICK=$(command -v magick || true)

fail=0
pass=0

ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$1"; }
no() { fail=$((fail + 1)); printf '  FAIL %s\n' "$1"; }
check() { if eval "$2"; then ok "$1"; else no "$1"; fi; }

if [[ -z "$MAGICK" ]]; then
    printf 'SKIP: magick not installed\n'
    exit 0
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# 捕获一次运行: OUT/RC/ERR
capture() {
    OUT=$("$@" 2>"$TMP/last_err")
    RC=$?
    ERR=$(<"$TMP/last_err")
}

make_fixture() {
    "$MAGICK" -size 2x2 xc:white \
        -fill '#ff0000' -draw 'point 0,0' \
        -fill '#00ff00' -draw 'point 1,0' \
        -fill '#0000ff' -draw 'point 0,1' \
        -fill '#ffff00' -draw 'point 1,1' "$1"
}

pixel() { "$MAGICK" "$1" -format "%[pixel:p{$2,$3}]" info:; }

FIXTURE="$TMP/fixture.png"
make_fixture "$FIXTURE"
ORIG_TL=$(pixel "$FIXTURE" 0 0)
ORIG_TR=$(pixel "$FIXTURE" 1 0)
ORIG_BL=$(pixel "$FIXTURE" 0 1)
ORIG_BR=$(pixel "$FIXTURE" 1 1)

# mock xclip (PATH 前置, 由环境变量控制目标/图片/文本)
mkdir -p "$TMP/bin"
cat > "$TMP/bin/xclip" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${MOCK_XCLIP_LOG:-/dev/null}"
last="${!#}"
if [[ "$last" == "TARGETS" ]]; then
    [[ -f "${MOCK_TARGETS_FILE:-}" ]] || exit 1
    cat "$MOCK_TARGETS_FILE"
elif [[ "$last" == image/* ]]; then
    [[ -f "${MOCK_IMAGE_FILE:-}" ]] || exit 1
    cat "$MOCK_IMAGE_FILE"
elif [[ " $* " == *" -o "* ]]; then
    [[ -f "${MOCK_TEXT_FILE:-}" ]] || exit 1
    cat "$MOCK_TEXT_FILE"
else
    exit 1
fi
EOF
chmod +x "$TMP/bin/xclip"
export PATH="$TMP/bin:$PATH"

# ================ A: 三种操作真实往返 ================
printf '\n[A] 操作与像素方向\n'

run_op() {
    local name=$1 op=$2 arg=$3 exp=$4
    local dir="$TMP/op_$name"
    mkdir -p "$dir"
    cp "$FIXTURE" "$dir/photo.png"
    local src="$dir/photo.png" out_file="$dir/$exp"
    capture bash "$TOOL" "$op" "$arg" "$src"
    check "A-$name rc=0" '[[ $RC -eq 0 ]]'
    check "A-$name 输出仅最终绝对路径" '[[ $OUT == "$out_file" && $OUT != *$'\''\n'\''* ]]'
    check "A-$name 源文件未修改" 'cmp -s "$src" "$FIXTURE"'
    check "A-$name 目标存在" '[[ -f "$out_file" ]]'
    local tl tr bl br
    tl=$(pixel "$out_file" 0 0)
    tr=$(pixel "$out_file" 1 0)
    bl=$(pixel "$out_file" 0 1)
    br=$(pixel "$out_file" 1 1)
    case "$name" in
        fliph) check "A-flip h 像素左右交换" '[[ $tl == "$ORIG_TR" && $tr == "$ORIG_TL" && $bl == "$ORIG_BR" && $br == "$ORIG_BL" ]]' ;;
        flipv) check "A-flip v 像素上下交换" '[[ $tl == "$ORIG_BL" && $tr == "$ORIG_BR" && $bl == "$ORIG_TL" && $br == "$ORIG_TR" ]]' ;;
        rot180) check "A-rotate 180 像素对角交换" '[[ $tl == "$ORIG_BR" && $tr == "$ORIG_BL" && $bl == "$ORIG_TR" && $br == "$ORIG_TL" ]]' ;;
        rot90) check "A-rotate 90 顺时针像素" '[[ $tl == "$ORIG_BL" && $tr == "$ORIG_TL" && $bl == "$ORIG_BR" && $br == "$ORIG_TR" ]]' ;;
        rot270) check "A-rotate 270 顺时针像素" '[[ $tl == "$ORIG_TR" && $tr == "$ORIG_BR" && $bl == "$ORIG_TL" && $br == "$ORIG_BL" ]]' ;;
    esac
}
run_op fliph flip h photo-flip-h.png
run_op flipv flip v photo-flip-v.png
run_op rot180 rotate 180 photo-rot180.png
run_op rot90 rotate 90 photo-rot90.png
run_op rot270 rotate 270 photo-rot270.png

rect="$TMP/rect.png"
"$MAGICK" -size 4x2 xc:white "$rect"
capture bash "$TOOL" rotate 90 "$rect"
check "A-rot90 非方图交换宽高" '[[ $RC -eq 0 && $("$MAGICK" identify -format "%wx%h" "$OUT") == "2x4" ]]'
capture bash "$TOOL" rotate 270 "$rect"
check "A-rot270 非方图交换宽高" '[[ $RC -eq 0 && $("$MAGICK" identify -format "%wx%h" "$OUT") == "2x4" ]]'

# ================ B: 命名/碰撞/扩展名/相对路径 ================
printf '\n[B] 命名与碰撞\n'

dir="$TMP/naming"; mkdir -p "$dir"
cp "$FIXTURE" "$dir/my photo.PNG"
capture bash "$TOOL" flip h "$dir/my photo.PNG"
check "B1 空格路径与扩展名保持" '[[ $RC -eq 0 && $OUT == "$dir/my photo-flip-h.PNG" && -f "$OUT" ]]'

capture bash "$TOOL" flip h "$dir/my photo.PNG"
check "B2 已有目标 → -2" '[[ $RC -eq 0 && $OUT == "$dir/my photo-flip-h-2.PNG" && -f "$OUT" ]]'

printf 'sentinel' > "$dir/my photo-flip-h-3.PNG"
capture bash "$TOOL" flip v "$dir/my photo.PNG"
check "B3 跳过已存在 -3? (flip v 名不同不碰撞)" '[[ $RC -eq 0 && $OUT == "$dir/my photo-flip-v.PNG" ]]'

capture bash "$TOOL" flip h "$dir/my photo.PNG"
check "B4 跳过既有文件名递增到 -4 且不覆盖 sentinel" '[[ $RC -eq 0 && $OUT == "$dir/my photo-flip-h-4.PNG" && -f "$OUT" && $(cat "$dir/my photo-flip-h-3.PNG") == sentinel ]]'

dir="$TMP/relative"; mkdir -p "$dir"
cp "$FIXTURE" "$dir/rel.png"
OUT=$(cd "$dir" && bash "$TOOL" flip h rel.png 2>"$TMP/last_err"); RC=$?; ERR=$(<"$TMP/last_err")
check "B5 相对输入 → 输出绝对路径" '[[ $RC -eq 0 && $OUT == "$dir/rel-flip-h.png" && -f "$OUT" ]]'

dir="$TMP/jpg"; mkdir -p "$dir"
"$MAGICK" "$FIXTURE" "$dir/UPPER.JPEG"
capture bash "$TOOL" rotate 180 "$dir/UPPER.JPEG"
check "B6 JPEG 大写扩展名保持" '[[ $RC -eq 0 && $OUT == "$dir/UPPER-rot180.JPEG" && -f "$OUT" ]]'
check "B6b 输出是有效 JPEG" '[[ $("$MAGICK" identify -format "%m" "$OUT") == JPEG ]]'

# ================ C: 参数与输入校验 ================
printf '\n[C] 输入校验\n'

dir="$TMP/errors"; mkdir -p "$dir"
cp "$FIXTURE" "$dir/photo.png"
mkdir -p "$dir/adir"
cp "$FIXTURE" "$dir/photo.gif"
cp "$FIXTURE" "$dir/noext"

capture bash "$TOOL"
check "C1 无参数 → 非 0 + stderr" '[[ $RC -ne 0 && -n $ERR && -z $OUT ]]'

capture bash "$TOOL" flip x "$dir/photo.png"
check "C2 非法方向 → 非 0" '[[ $RC -ne 0 && -n $ERR && -z $OUT ]]'

capture bash "$TOOL" rotate 45 "$dir/photo.png"
check "C3 非法旋转角度 → 非 0" '[[ $RC -ne 0 && -n $ERR && -z $OUT ]]'

capture bash "$TOOL" flip h "$dir/missing.png"
check "C4 文件不存在 → 非 0" '[[ $RC -ne 0 && -n $ERR && -z $OUT ]]'

capture bash "$TOOL" flip h "$dir/adir"
check "C5 目录输入 → 非 0" '[[ $RC -ne 0 && -n $ERR && -z $OUT ]]'

capture bash "$TOOL" flip h "$dir/noext"
check "C6 无扩展名 → 非 0" '[[ $RC -ne 0 && -n $ERR && -z $OUT ]]'

capture bash "$TOOL" flip h "$dir/photo.gif"
check "C7 不支持格式 → 非 0" '[[ $RC -ne 0 && -n $ERR && -z $OUT ]]'
check "C8 失败不产生输出" '[[ ! -e "$dir/photo.gif-flip-h.png" && ! -e "$dir/photo-flip-h.gif" && ! -e "$dir/noext-flip-h" && ! -e "$dir/adir-flip-h" ]]'

capture env MAGICK_CMD="$TMP/no-such-magick" bash "$TOOL" flip h "$dir/photo.png"
check "C9 magick 缺失 → 非 0 + stderr" '[[ $RC -ne 0 && -n $ERR && -z $OUT && ! -e "$dir/photo-flip-h.png" ]]'

# ================ D: 失败清理 ================
printf '\n[D] 原子性与失败清理\n'

cat > "$TMP/mock-magick-fail" <<'EOF'
#!/usr/bin/env bash
last="${!#}"
printf 'partial-data' > "$last"
echo "mock magick failed" >&2
exit 1
EOF
chmod +x "$TMP/mock-magick-fail"

dir="$TMP/atomic"; mkdir -p "$dir"
cp "$FIXTURE" "$dir/photo.png"
capture env MAGICK_CMD="$TMP/mock-magick-fail" bash "$TOOL" flip h "$dir/photo.png"
check "D1 magick 失败 → 非 0、无 stdout、stderr 携带原因" '[[ $RC -ne 0 && -z $OUT && $ERR == *"mock magick failed"* ]]'
check "D2 失败无最终输出" '[[ ! -e "$dir/photo-flip-h.png" ]]'
check "D3 失败清理临时文件" '[[ -z $(find "$dir" -maxdepth 1 -name ".media-transform.*" -print) ]]'
check "D4 源文件未修改" 'cmp -s "$dir/photo.png" "$FIXTURE"'

# ================ E: magick 参数顺序与质量 ================
printf '\n[E] magick 参数\n'

cat > "$TMP/mock-magick-args" <<'EOF'
#!/usr/bin/env bash
{
    for a in "$@"; do printf '%s\n' "$a"; done
} > "${MOCK_MAGICK_LOG:-/dev/null}"
last="${!#}"
printf 'ok' > "$last"
exit 0
EOF
chmod +x "$TMP/mock-magick-args"

dir="$TMP/args"; mkdir -p "$dir"
cp "$FIXTURE" "$dir/a.jpg"
cp "$FIXTURE" "$dir/a.webp"
cp "$FIXTURE" "$dir/a.png"
LOG="$dir/magick.log"

capture env MAGICK_CMD="$TMP/mock-magick-args" MOCK_MAGICK_LOG="$LOG" bash "$TOOL" flip h "$dir/a.jpg"
check "E1 JPEG 调用成功" '[[ $RC -eq 0 && -f "$dir/a-flip-h.jpg" ]]'
auto_line=$(grep -n '^-auto-orient$' "$LOG" | cut -d: -f1)
op_line=$(grep -n '^-flop$' "$LOG" | cut -d: -f1)
check "E2 -auto-orient 在 -flop 之前" '[[ -n $auto_line && -n $op_line && $auto_line -lt $op_line ]]'
q_line=$(grep -n '^-quality$' "$LOG" | cut -d: -f1)
val_line=$(grep -n '^100$' "$LOG" | cut -d: -f1)
check "E3 JPEG 带 -quality 100" '[[ -n $q_line && -n $val_line && $q_line -lt $val_line ]]'
check "E4 JPEG 无 lossless define" '! grep -q "^webp:lossless=true$" "$LOG"'

capture env MAGICK_CMD="$TMP/mock-magick-args" MOCK_MAGICK_LOG="$LOG" bash "$TOOL" flip v "$dir/a.webp"
check "E5 WebP 带 lossless define" '[[ $RC -eq 0 && -f "$dir/a-flip-v.webp" ]] && grep -q "^webp:lossless=true$" "$LOG" && grep -q "^-define$" "$LOG"'
check "E6 WebP 无 -quality" '! grep -q "^-quality$" "$LOG"'

capture env MAGICK_CMD="$TMP/mock-magick-args" MOCK_MAGICK_LOG="$LOG" bash "$TOOL" rotate 180 "$dir/a.png"
check "E7 PNG 无 -quality/define" '[[ $RC -eq 0 && -f "$dir/a-rot180.png" ]] && ! grep -q "^-quality$" "$LOG" && ! grep -q "webp:lossless" "$LOG"'
check "E8 rotate 180 传参顺序 -auto-orient 后 -rotate 180" '[[ $(grep -n "^-auto-orient$" "$LOG" | cut -d: -f1) -lt $(grep -n "^-rotate$" "$LOG" | cut -d: -f1) && $(grep -n "^-rotate$" "$LOG" | cut -d: -f1) -lt $(grep -n "^180$" "$LOG" | cut -d: -f1) ]]'

capture env MAGICK_CMD="$TMP/mock-magick-args" MOCK_MAGICK_LOG="$LOG" bash "$TOOL" rotate 90 "$dir/a.png"
check "E9 rotate 90 传参顺序 -auto-orient 后 -rotate 90" '[[ $RC -eq 0 && -f "$dir/a-rot90.png" ]] && [[ $(grep -n "^-auto-orient$" "$LOG" | cut -d: -f1) -lt $(grep -n "^-rotate$" "$LOG" | cut -d: -f1) && $(grep -n "^-rotate$" "$LOG" | cut -d: -f1) -lt $(grep -n "^90$" "$LOG" | cut -d: -f1) ]]'

capture env MAGICK_CMD="$TMP/mock-magick-args" MOCK_MAGICK_LOG="$LOG" bash "$TOOL" rotate 270 "$dir/a.png"
check "E10 rotate 270 传参顺序 -auto-orient 后 -rotate 270" '[[ $RC -eq 0 && -f "$dir/a-rot270.png" ]] && [[ $(grep -n "^-auto-orient$" "$LOG" | cut -d: -f1) -lt $(grep -n "^-rotate$" "$LOG" | cut -d: -f1) && $(grep -n "^-rotate$" "$LOG" | cut -d: -f1) -lt $(grep -n "^270$" "$LOG" | cut -d: -f1) ]]'

# ================ F: 剪贴板图片 ================
printf '\n[F] 剪贴板图片\n'

mkdir -p "$TMP/datebin"
cat > "$TMP/datebin/date" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' '20261217-143205'
EOF
chmod +x "$TMP/datebin/date"

mkdir -p "$TMP/clip"
printf 'TARGETS\nUTF8_STRING\nimage/png\n' > "$TMP/targets_png.txt"
printf 'image/jpeg\nimage/png\n' > "$TMP/targets_need_png.txt"
printf 'image/jpeg\n' > "$TMP/targets_jpeg.txt"
cp "$FIXTURE" "$TMP/clip/source.png"
printf 'not-a-file-path' > "$TMP/clip/text.txt"

CLIPBIN="$TMP/datebin:$PATH"
MSRV="$TMP/srv"; mkdir -p "$MSRV" "$TMP/home"
MOCKT="$TMP/xclip_targets"; MOCKB="$TMP/xclip_targets_bin"; MOCKJ="$TMP/xclip_targets_jpeg"
MOCKI="$TMP/clip/source.png"
MOCKTXT="$TMP/clip/text.txt"
LOGX="$TMP/xclip.log"

capture env PATH="$CLIPBIN" XCLIP_CMD="$TMP/bin/xclip" MOCK_XCLIP_LOG="$LOGX" \
    MOCK_TARGETS_FILE="$TMP/targets_png.txt" MOCK_IMAGE_FILE="$MOCKI" MOCK_TEXT_FILE="$MOCKTXT" \
    MEDIA_TRANSFORM_CLIP_DIR="$MSRV" \
    bash "$TOOL" flip h --clipboard
check "F1 剪贴板图片 rc=0 输出命名" '[[ $RC -eq 0 && $OUT == "$MSRV/clip-20261217-143205-flip-h.png" && -f "$OUT" ]]'
check "F2 输出 PNG" '[[ $("$MAGICK" identify -format "%m" "$OUT") == PNG ]]'
check "F3 输出像素为水平翻转" '[[ $(pixel "$OUT" 0 0) == "$ORIG_TR" && $(pixel "$OUT" 1 0) == "$ORIG_TL" ]]'
check "F4 读取 image/png (优先于其它图片 target)" 'grep -q -- "-t image/png" "$LOGX"'
check "F5 图片优先时不读文本" '! grep -q -- "-selection clipboard -o$" "$LOGX"'

capture env PATH="$CLIPBIN" XCLIP_CMD="$TMP/bin/xclip" MOCK_XCLIP_LOG="$LOGX" \
    MOCK_TARGETS_FILE="$TMP/targets_need_png.txt" MOCK_IMAGE_FILE="$MOCKI" MOCK_TEXT_FILE="$MOCKTXT" \
    MEDIA_TRANSFORM_CLIP_DIR="$MSRV" \
    bash "$TOOL" flip h --clipboard
check "F6 多 target 仍优先 image/png" '[[ $RC -eq 0 && $OUT == "$MSRV/clip-20261217-143205-flip-h-2.png" && -f "$OUT" ]]'
check "F6b 日志最后请求 image/png" '[[ $(tail -n1 "$LOGX") == *"-t image/png" ]]'

capture env PATH="$CLIPBIN" XCLIP_CMD="$TMP/bin/xclip" MOCK_XCLIP_LOG="$LOGX" \
    MOCK_TARGETS_FILE="$TMP/targets_jpeg.txt" MOCK_IMAGE_FILE="$MOCKI" MOCK_TEXT_FILE="$MOCKTXT" \
    MEDIA_TRANSFORM_CLIP_DIR="$MSRV" \
    bash "$TOOL" flip v --clipboard
check "F7 仅 image/jpeg 时读取它" '[[ $RC -eq 0 && -f "$OUT" ]]'
check "F7b 日志含 -t image/jpeg" 'grep -q -- "-t image/jpeg" "$LOGX"'

# 默认输出 ~/Pictures
capture env PATH="$CLIPBIN" HOME="$TMP/home" XCLIP_CMD="$TMP/bin/xclip" MOCK_XCLIP_LOG="$LOGX" \
    MOCK_TARGETS_FILE="$TMP/targets_png.txt" MOCK_IMAGE_FILE="$MOCKI" MOCK_TEXT_FILE="$MOCKTXT" \
    bash "$TOOL" rotate 180 --clipboard
check "F8 默认输出 $HOME/Pictures" '[[ $RC -eq 0 && $OUT == "$TMP/home/Pictures/clip-20261217-143205-rot180.png" && -f "$OUT" ]]'
check "F9 不建 Fixed 子目录" '[[ ! -e "$TMP/home/Pictures/Fixed" ]]'

capture env PATH="$CLIPBIN" XCLIP_CMD="$TMP/bin/xclip" MOCK_XCLIP_LOG="$LOGX" \
    MOCK_TARGETS_FILE="$TMP/targets_png.txt" MOCK_IMAGE_FILE="$TMP/empty" MOCK_TEXT_FILE="$MOCKTXT" \
    MEDIA_TRANSFORM_CLIP_DIR="$MSRV" \
    bash "$TOOL" flip h --clipboard
check "F10 剪贴板图片为空 → 非 0 无输出" '[[ $RC -ne 0 && -z $OUT && -n $ERR ]]'

capture env PATH="$CLIPBIN" XCLIP_CMD="$TMP/no-such-xclip" bash "$TOOL" flip h --clipboard
check "F11 xclip 缺失 → 非 0" '[[ $RC -ne 0 && -z $OUT && -n $ERR ]]'

# ================ G: 剪贴板文本 ================
printf '\n[G] 剪贴板文本\n'

printf 'TARGETS\nUTF8_STRING\ntext/plain;charset=utf-8\n' > "$TMP/targets_text.txt"
dir="$TMP/cliptext"; mkdir -p "$dir"
cp "$FIXTURE" "$dir/fromclip.png"
printf '  %s\n\n' "$dir/fromclip.png" > "$TMP/clip/textpath.txt"

: > "$LOGX"
capture env XCLIP_CMD="$TMP/bin/xclip" MOCK_XCLIP_LOG="$LOGX" \
    MOCK_TARGETS_FILE="$TMP/targets_text.txt" MOCK_TEXT_FILE="$TMP/clip/textpath.txt" \
    bash "$TOOL" flip v --clipboard
check "G1 剪贴板文本路径(带空白/换行)走文件流程" '[[ $RC -eq 0 && $OUT == "$dir/fromclip-flip-v.png" && -f "$OUT" ]]'
check "G2 源文件未修改" 'cmp -s "$dir/fromclip.png" "$FIXTURE"'
check "G3 像素为垂直翻转" '[[ $(pixel "$OUT" 0 0) == "$ORIG_BL" && $(pixel "$OUT" 1 0) == "$ORIG_BR" ]]'

printf '  /nonexistent/nope.png\n' > "$TMP/clip/badpath.txt"
capture env XCLIP_CMD="$TMP/bin/xclip" MOCK_XCLIP_LOG="$LOGX" \
    MOCK_TARGETS_FILE="$TMP/targets_text.txt" MOCK_TEXT_FILE="$TMP/clip/badpath.txt" \
    bash "$TOOL" flip h --clipboard
check "G4 不存在路径 → 非 0 无输出" '[[ $RC -ne 0 && -z $OUT && -n $ERR ]]'

printf '   \n' > "$TMP/clip/emptytext.txt"
capture env XCLIP_CMD="$TMP/bin/xclip" MOCK_XCLIP_LOG="$LOGX" \
    MOCK_TARGETS_FILE="$TMP/targets_text.txt" MOCK_TEXT_FILE="$TMP/clip/emptytext.txt" \
    bash "$TOOL" flip h --clipboard
check "G5 空白文本 → 非 0 无输出" '[[ $RC -ne 0 && -z $OUT && -n $ERR ]]'

: > "$TMP/targets_empty.txt"
: > "$TMP/clip/empty.txt"
capture env XCLIP_CMD="$TMP/bin/xclip" MOCK_XCLIP_LOG="$LOGX" \
    MOCK_TARGETS_FILE="$TMP/targets_empty.txt" MOCK_TEXT_FILE="$TMP/clip/empty.txt" \
    bash "$TOOL" flip h --clipboard
check "G6 空剪贴板 → 非 0 无输出" '[[ $RC -ne 0 && -z $OUT && -n $ERR ]]'

printf '\n%d passed, %d failed\n' "$pass" "$fail"
((fail == 0))
