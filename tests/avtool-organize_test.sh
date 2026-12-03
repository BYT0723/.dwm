#!/usr/bin/env bash
# avtool.sh organize 分类回归测试 (mock curl, 无网络/无写盘)
#   A. JavBus 无演员但聚合搜索 (DUGA) 有演员 → 按演员分类 (原 bug: 停在 _未识别)
#   B. 所有源都无演员 → 保持 _未识别
#   C. 聚合搜索里 number 不匹配的结果不得采用
#   D. 聚合搜索不可用 (404) 时回退直查 JavBus
#   E. 多个源命中时取演员最多的结果 (→ _共演)
#   F. "有演员番号" 只统计演员数 > 0 的番号
# 运行: bash tests/avtool-organize_test.sh

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
AVTOOL="$ROOT/tools/avtool.sh"
TMPD=$(mktemp -d)
trap 'rm -rf "$TMPD"' EXIT

FAIL=0
PASS=0
ok() { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
no() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; }
check() { if eval "$2"; then ok "$1"; else no "$1"; fi; }

BIN="$TMPD/bin"
mkdir -p "$BIN"
cat >"$BIN/curl" <<'EOF'
#!/usr/bin/env bash
args="$*"
case "$args" in
*"wp-json/wp/v2/posts"*)
    [ -n "${AVWIKI_FIXTURE:-}" ] && cat "$AVWIKI_FIXTURE"
    ;;
*"/v1/movies/search"*)
    [ -n "${SEARCH_FIXTURE:-}" ] && cat "$SEARCH_FIXTURE"
    ;;
*"/v1/movies/JavBus/"*)
    [ -n "${JAVBUS_FIXTURE:-}" ] && cat "$JAVBUS_FIXTURE"
    ;;
esac
exit 0
EOF
chmod +x "$BIN/curl"

# run_case <name> <file> <search-json> <javbus-json> ; 输出 stdout
run_case() {
    local name=$1 file=$2 search=$3 javbus=$4 avwiki=${5:-} extra=${6:-}
    local src="$TMPD/src/$name" dst="$TMPD/dst/$name"
    mkdir -p "$src" "$dst"
    : >"$src/$file"
    [ -n "$extra" ] && : >"$src/$extra"
    printf '%s' "$search" >"$TMPD/$name.search.json"
    printf '%s' "$javbus" >"$TMPD/$name.javbus.json"
    printf '%s' "$avwiki" >"$TMPD/$name.avwiki.json"
    SEARCH_FIXTURE="$TMPD/$name.search.json" JAVBUS_FIXTURE="$TMPD/$name.javbus.json" \
        AVWIKI_FIXTURE="$TMPD/$name.avwiki.json" \
        PATH="$BIN:$PATH" bash "$AVTOOL" organize "$src" "$dst" --dry-run 2>&1
}

# 构造 av-wiki WordPress REST 响应: 一个 dd 内多个 <a> 女优
avwiki_json() {
    local links="" n
    for n in "$@"; do links+="<a href=x>$n</a> "; done
    printf '[{"content":{"rendered":"<dl><dt>AV女優名</dt><dd>%s</dd></dl>"}}]' "$links"
}

JAVBUS_NONE='{"data":{"id":"HAWA-319","number":"HAWA-319","title":"title only","actors":[]}}'

echo "== A: 聚合搜索补全演员 =="
out=$(run_case A HAWA-319.mp4 '{"data":[
 {"provider":"DUGA","id":"cosmos-0327","number":"HAWA-319","title":"duga title","actors":["わか"]},
 {"provider":"JavBus","id":"HAWA-319","number":"HAWA-319","title":"javbus title","actors":[]}]}' "$JAVBUS_NONE")
check "分类到演员目录" 'grep -q -- "-> ./わか/HAWA-319.mp4" <<<"$out"'
check "不再落入 _未识别" '! grep -q -- "-> ./_未识别/HAWA-319.mp4" <<<"$out"'

echo "== B: 所有源都无演员 =="
out=$(run_case B HSODA-055.mp4 '{"data":[{"provider":"JavBus","id":"HSODA-055","number":"HSODA-055","title":"x","actors":[]}]}' \
    '{"data":{"id":"HSODA-055","number":"HSODA-055","title":"x","actors":[]}}')
check "保持 _未识别" 'grep -q -- "-> ./_未识别/HSODA-055.mp4" <<<"$out"'

echo "== C: number 不匹配的结果不采用 =="
out=$(run_case C PRED-399.mp4 '{"data":[{"provider":"DUGA","id":"wrong","number":"OTHER-999","title":"y","actors":["别人"]}]}' \
    '{"data":{"id":"PRED-399","number":"PRED-399","title":"y","actors":[]}}')
check "忽略错番号演员" '! grep -q -- "-> ./别人/" <<<"$out"'
check "保持 _未识别" 'grep -q -- "-> ./_未识别/PRED-399.mp4" <<<"$out"'

echo "== D: 搜索端点不可用时回退 JavBus =="
out=$(run_case D FJIN-174.mp4 '{"error":{"code":404,"message":"info not found"}}' \
    '{"data":{"id":"FJIN-174","number":"FJIN-174","title":"z","actors":["糸井瑠花"]}}')
check "回退后按 JavBus 演员分类" 'grep -q -- "-> ./糸井瑠花/FJIN-174.mp4" <<<"$out"'

echo "== E: 取演员最多的结果 =="
out=$(run_case E SDDE-671.mp4 '{"data":[
 {"provider":"DUGA","id":"a","number":"SDDE-671","title":"t","actors":["一人"]},
 {"provider":"OTHER","id":"b","number":"SDDE-671","title":"t","actors":["甲","乙"]}]}' \
    '{"data":{"id":"SDDE-671","number":"SDDE-671","title":"t","actors":[]}}')
check "多人 → _共演" 'grep -q -- "-> ./_共演/SDDE-671.mp4" <<<"$out"'

echo "== F: 有演员番号只统计演员数>0 =="
out=$(run_case F OFSD-002.mp4 '{"data":[
 {"provider":"JavBus","id":"OFSD-002","number":"OFSD-002","title":"t","actors":[]},
 {"provider":"JavBus","id":"OFSD-002","number":"OFSD-002","title":"t","actors":["x"]}]}' \
    '{"data":{"id":"OFSD-002","number":"OFSD-002","title":"t","actors":[]}}' '' ZZZZ-001.mp4)
check "计数为 1/2 (无演员番号不计入)" 'grep -q "有演员番号 1/2" <<<"$out"'

echo "== G: av-wiki 优先于 MetaTube 角色名 =="
out=$(run_case G HAWA-319.mp4 '{"data":[{"provider":"DUGA","id":"cosmos-0327","number":"HAWA-319","title":"t","actors":["わか"]}]}' \
    "$JAVBUS_NONE" "$(avwiki_json 美園和花)")
check "采用 av-wiki 的真名" 'grep -q -- "-> ./美園和花/HAWA-319.mp4" <<<"$out"'
check "不采用 DUGA 的角色名" '! grep -q -- "-> ./わか/" <<<"$out"'

echo "== H: av-wiki 多人 → _共演 =="
out=$(run_case H PRED-399.mp4 '{"error":{"code":404,"message":"info not found"}}' "$JAVBUS_NONE" \
    "$(avwiki_json 甲 乙)")
check "av-wiki 多人 → _共演" 'grep -q -- "-> ./_共演/PRED-399.mp4" <<<"$out"'

echo
if [ "$FAIL" = 0 ]; then
    echo "全部通过 ($PASS)"
else
    echo "失败 $FAIL / 通过 $PASS"
fi
exit "$FAIL"
