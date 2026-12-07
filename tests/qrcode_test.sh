#!/usr/bin/env bash
# tools/qrcode.sh 回归测试
#   A. generate: UTF-8/多行 round-trip、文件名/权限、空/超长、非法 env、dir
#   B. scan: 正常 / 不存在 / 非图片 / 无码图
#   C. clipboard: clip-kind/clip-text/scan-clipboard (mock xclip)
#
# 运行: bash tests/qrcode_test.sh

set -uo pipefail

DWM=${DWM:-"$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"}
TOOL="$DWM/tools/qrcode.sh"
pass=0
fail=0

ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$1"; }
no() { fail=$((fail + 1)); printf '  FAIL %s\n' "$1"; }
check() { if eval "$2"; then ok "$1"; else no "$1"; fi; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

for c in qrencode zbarimg; do
    command -v "$c" >/dev/null 2>&1 || {
        printf 'SKIP: %s not installed\n' "$c"
        exit 0
    }
done

# ---------- clipboard mock (xclip) ----------
export MOCK_TEXT_FILE="$TMP/clip.txt"
export MOCK_TARGETS_FILE="$TMP/targets.txt"
export MOCK_IMAGE_FILE="$TMP/clip.png"

printf 'clipboard image payload' | qrencode -8 -s 8 -m 2 -o "$MOCK_IMAGE_FILE"

mkdir -p "$TMP/bin"
cat >"$TMP/bin/xclip" <<'EOF'
#!/usr/bin/env bash
target=""
out=0
while (($#)); do
    case "$1" in
    -selection) shift ;;
    -t) shift; target="$1" ;;
    -o | --output) out=1 ;;
    esac
    shift
done
if [[ "$target" == TARGETS ]]; then
    [[ -f "${MOCK_TARGETS_FILE:-}" ]] && cat "$MOCK_TARGETS_FILE"
    exit 0
fi
if ((out)); then
    if [[ "$target" == image/* ]]; then
        [[ -f "${MOCK_IMAGE_FILE:-}" ]] && cat "$MOCK_IMAGE_FILE"
        exit 0
    fi
    [[ -f "${MOCK_TEXT_FILE:-}" ]] && cat "$MOCK_TEXT_FILE"
    exit 0
fi
exit 1
EOF
chmod +x "$TMP/bin/xclip"
export PATH="$TMP/bin:$PATH"

# ---------------- A: generate ----------------

printf 'https://example.com/测试?a=1&b=2' >"$TMP/in1.txt"
png=$(QRCODE_DIR="$TMP/qr" "$TOOL" generate <"$TMP/in1.txt" 2>"$TMP/err")
rc=$?
check "A1 generate rc=0 且输出路径存在" '[[ $rc -eq 0 && -f "$png" ]]'
check "A2 输出为 PNG" '[[ "$(file -b --mime-type "$png" 2>/dev/null)" == image/png ]]'
dec=$(QRCODE_DIR="$TMP/qr" "$TOOL" scan "$png" 2>/dev/null)
check "A3 UTF-8 round-trip" '[[ "$dec" == "$(cat "$TMP/in1.txt")" ]]'

printf '你好世界' >"$TMP/in3.txt"
png3=$(QRCODE_DIR="$TMP/qr" "$TOOL" generate <"$TMP/in3.txt" 2>/dev/null)
dec3=$(QRCODE_DIR="$TMP/qr" "$TOOL" scan "$png3" 2>/dev/null)
check "A3b CJK round-trip (zbar Latin-1 修复)" '[[ "$dec3" == "$(cat "$TMP/in3.txt")" ]]'

printf 'line1\nline2\nline3' >"$TMP/in2.txt"
png2=$(QRCODE_DIR="$TMP/qr" "$TOOL" generate <"$TMP/in2.txt" 2>/dev/null)
dec2=$(QRCODE_DIR="$TMP/qr" "$TOOL" scan "$png2" 2>/dev/null)
check "A4 多行 round-trip" '[[ "$dec2" == "$(cat "$TMP/in2.txt")" ]]'

base=$(basename "$png")
check "A5 文件名格式且不含原文" '[[ "$base" =~ ^qr-[0-9]{8}-[0-9]{6}-[0-9]+\.png$ ]]'

mode=$(stat -c %a "$png")
check "A6 文件权限 0644" '[[ "$mode" == 644 ]]'

printf '' | QRCODE_DIR="$TMP/qr-empty" "$TOOL" generate >"$TMP/out" 2>"$TMP/err"
rc=$?
check "A7 空输入 rc!=0" '((rc != 0))'
check "A7b 空输入不产出文件" '! compgen -G "$TMP/qr-empty/*" >/dev/null'

python3 -c 'import sys; sys.stdout.write("a" * 4000)' >"$TMP/big.txt"
QRCODE_DIR="$TMP/qr-big" "$TOOL" generate <"$TMP/big.txt" >"$TMP/out" 2>"$TMP/err"
rc=$?
check "A8 超长 rc!=0" '((rc != 0))'
check "A8b 超长无残留文件" '! compgen -G "$TMP/qr-big/*" >/dev/null && ! compgen -G "$TMP/qr-big/.qr-*" >/dev/null'
check "A8c 超长有 stderr 提示" '[[ -s "$TMP/err" ]]'

pngf=$(QRCODE_DIR="$TMP/qr-fallback" QRCODE_ECC=Z QRCODE_SCALE=abc QRCODE_MARGIN=-1 \
    "$TOOL" generate <<<'ok' 2>/dev/null)
rc=$?
check "A9 非法 env 回退默认" '[[ $rc -eq 0 && -f "$pngf" ]]'

dir=$(QRCODE_DIR="$TMP/qr-dir" "$TOOL" dir)
rc=$?
check "A10 dir 输出并建目录" '[[ $rc -eq 0 && "$dir" == "$TMP/qr-dir" && -d "$dir" ]]'
dir2=$(QRCODE_DIR="$TMP/qr-dir" "$TOOL" dir)
check "A10b dir 幂等" '[[ "$dir2" == "$dir" ]]'

# ---------------- B: scan ----------------

"$TOOL" scan "$TMP/nope.png" >/dev/null 2>&1
rc=$?
check "B1 不存在文件 rc!=0" '((rc != 0))'

printf 'not an image' >"$TMP/notimg.txt"
"$TOOL" scan "$TMP/notimg.txt" >/dev/null 2>&1
rc=$?
check "B2 非图片 rc!=0" '((rc != 0))'

if command -v convert >/dev/null 2>&1; then
    convert -size 200x200 xc:white "$TMP/blank.png" 2>/dev/null
    "$TOOL" scan "$TMP/blank.png" >/dev/null 2>&1
    rc=$?
    check "B3 无码图 rc!=0" '((rc != 0))'
fi

# ---------------- C: clipboard ----------------

printf 'clip text 你好' >"$MOCK_TEXT_FILE"
printf 'TARGETS\nUTF8_STRING\ntext/plain\n' >"$MOCK_TARGETS_FILE"
out=$("$TOOL" clip-kind)
check "C1 文本 target → text" '[[ "$out" == text ]]'
out=$("$TOOL" clip-text)
check "C2 clip-text 原样输出" '[[ "$out" == "clip text 你好" ]]'

pngc=$("$TOOL" clip-text | QRCODE_DIR="$TMP/qr-clip" "$TOOL" generate 2>/dev/null)
decc=$("$TOOL" scan "$pngc" 2>/dev/null)
check "C3 clip-text 可直接生成" '[[ "$decc" == "clip text 你好" ]]'

printf 'TARGETS\nimage/png\n' >"$MOCK_TARGETS_FILE"
out=$("$TOOL" clip-kind)
check "C4 图片 target → image" '[[ "$out" == image ]]'
deci=$("$TOOL" scan-clipboard 2>/dev/null)
rc=$?
check "C5 scan-clipboard 解码" '[[ $rc -eq 0 && "$deci" == "clipboard image payload" ]]'

printf 'TARGETS\n' >"$MOCK_TARGETS_FILE"
out=$("$TOOL" clip-kind)
check "C6 无 target → empty" '[[ "$out" == empty ]]'
"$TOOL" scan-clipboard >/dev/null 2>&1
rc=$?
check "C7 无图 scan-clipboard rc=2" '[[ $rc -eq 2 ]]'

printf 'TARGETS\nUTF8_STRING\nimage/png\n' >"$MOCK_TARGETS_FILE"
out=$("$TOOL" clip-kind)
check "C8 文本+图片优先 image" '[[ "$out" == image ]]'

printf '\n%d passed, %d failed\n' "$pass" "$fail"
((fail == 0))
