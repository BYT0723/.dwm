#!/usr/bin/env bash
# web 经 project.json 解析 preview/file/type 的契约测试 (TDD):
#   project_type <dir>              → 小写 type，无/坏返回非零
#   project_preview <dir>           → 字段优先，回退 preview.*，都无返回非零
#   project_entry <dir>             → web 认 file 字段(含 wallpaper.html)，
#                                     回退 index.html；scene 遗留目录视为非法
#   find_project_dirs <root> <depth> <type> → 只返回含 project.json 且 type 匹配的目录
# 运行: bash tests/wallpaper-project-json_test.sh

DWM="$(cd "$(dirname "$0")/.." && pwd)"
TEST_DIR=$(mktemp -d)
trap 'rm -rf "$TEST_DIR"' EXIT

export HOME="$TEST_DIR/home"
mkdir -p "$HOME/.config/dwm" "$HOME/.local/state/dwm" "$HOME/.cache/wallpaper"

set -- # 避免误触发 wallpaper.sh 底部分派
# shellcheck disable=SC1090
source "$DWM/tools/wallpaper-lib.sh"

# ---- fixture ----
POOL="$TEST_DIR/pool"
mkdir -p "$POOL/web-a" "$POOL/web-custom" "$POOL/legacy-scene" \
    "$POOL/fallback-preview" "$POOL/no-preview" "$POOL/no-entry" "$POOL/bare" "$POOL/badjson"

# web-a: 标准 web（字段全命中）
printf '{"title":"A","preview":"preview.jpg","file":"index.html","type":"web"}' >"$POOL/web-a/project.json"
echo "<html></html>" >"$POOL/web-a/index.html"
echo "fakejpg" >"$POOL/web-a/preview.jpg"

# web-custom: file=wallpaper.html（3818900270 反例），无 index.html
printf '{"title":"C","preview":"preview.jpg","file":"wallpaper.html","type":"web"}' >"$POOL/web-custom/project.json"
echo "<html></html>" >"$POOL/web-custom/wallpaper.html"
echo "fakejpg" >"$POOL/web-custom/preview.jpg"

# legacy-scene: 旧 scene 遗留目录 (type=scene, 仅 scene.pkg, 无 web 入口) → 非法
printf '{"title":"S","preview":"preview.gif","file":"scene.json","type":"scene"}' >"$POOL/legacy-scene/project.json"
echo '{"pkg":1}' >"$POOL/legacy-scene/scene.pkg"
echo "fakegif" >"$POOL/legacy-scene/preview.gif"

# fallback-preview: 无 preview 字段，回退 preview.png
printf '{"title":"F","file":"index.html","type":"Web"}' >"$POOL/fallback-preview/project.json"
echo "<html></html>" >"$POOL/fallback-preview/index.html"
echo "fakepng" >"$POOL/fallback-preview/preview.png"

# no-preview: 无 preview 字段也无 preview.* 文件
printf '{"title":"N","file":"index.html","type":"web"}' >"$POOL/no-preview/project.json"
echo "<html></html>" >"$POOL/no-preview/index.html"

# no-entry: type web 但无入口文件
printf '{"title":"E","preview":"preview.jpg","file":"index.html","type":"web"}' >"$POOL/no-entry/project.json"
echo "fakejpg" >"$POOL/no-entry/preview.jpg"

# bare: 裸 index.html，无 project.json（新逻辑下非法）
echo "<html></html>" >"$POOL/bare/index.html"

# badjson: 损坏的 project.json + 存在的 index.html（回退 marker）
echo "{not json" >"$POOL/badjson/project.json"
echo "<html></html>" >"$POOL/badjson/index.html"
echo "fakepng" >"$POOL/badjson/preview.png"

fail=0
check() { # desc, cond
    if eval "$2"; then echo "PASS: $1"; else echo "FAIL: $1"; fail=1; fi
}

# ---- project_type ----
check "type: web 小写" '[ "$(project_type "$POOL/web-a")" = "web" ]'
check "type: Web 首字母大写归一化" '[ "$(project_type "$POOL/fallback-preview")" = "web" ]'
check "type: 无 project.json 返回非零" '! project_type "$POOL/bare" >/dev/null 2>&1'
check "type: 损坏 json 返回非零" '! project_type "$POOL/badjson" >/dev/null 2>&1'

# ---- project_preview ----
check "preview: 字段命中" '[ "$(project_preview "$POOL/web-a")" = "$POOL/web-a/preview.jpg" ]'
check "preview: 缺字段回退 preview.png" '[ "$(project_preview "$POOL/fallback-preview")" = "$POOL/fallback-preview/preview.png" ]'
check "preview: 损坏 json 回退 preview.png" '[ "$(project_preview "$POOL/badjson")" = "$POOL/badjson/preview.png" ]'
check "preview: 全无返回非零" '! project_preview "$POOL/no-preview" >/dev/null 2>&1'

# ---- project_entry ----
check "entry(web): 标准 index.html" '[ "$(project_entry "$POOL/web-a" web)" = "$POOL/web-a/index.html" ]'
check "entry(web): file=wallpaper.html 反例" '[ "$(project_entry "$POOL/web-custom" web)" = "$POOL/web-custom/wallpaper.html" ]'
check "entry(web): 缺 kind 时按 project.json type 推导" '[ "$(project_entry "$POOL/web-custom")" = "$POOL/web-custom/wallpaper.html" ]'
check "entry(web): 损坏 json 回退 index.html" '[ "$(project_entry "$POOL/badjson" web)" = "$POOL/badjson/index.html" ]'
check "entry(web): 无入口返回非零" '! project_entry "$POOL/no-entry" web >/dev/null 2>&1'
check "entry: 遗留 scene 目录返回非零" '! project_entry "$POOL/legacy-scene" >/dev/null 2>&1'
check "entry: 遗留 scene 目录 (传 kind) 返回非零" '! project_entry "$POOL/legacy-scene" web >/dev/null 2>&1'

# ---- find_project_dirs ----
web_dirs=$(find_project_dirs "$POOL" 3 web 2>/dev/null | sort)
check "find: web 含标准目录" 'printf "%s\n" "$web_dirs" | grep -qx "$POOL/web-a"'
check "find: web 含 wallpaper.html 目录" 'printf "%s\n" "$web_dirs" | grep -qx "$POOL/web-custom"'
check "find: web 含回退 preview 目录" 'printf "%s\n" "$web_dirs" | grep -qx "$POOL/fallback-preview"'
check "find: web 排除遗留 scene 目录" '! printf "%s\n" "$web_dirs" | grep -qx "$POOL/legacy-scene"'
check "find: web 排除裸 index.html 目录" '! printf "%s\n" "$web_dirs" | grep -qx "$POOL/bare"'
check "find: type 大小写无关 (WEB)" '[ -n "$(find_project_dirs "$POOL" 3 WEB 2>/dev/null)" ]'
check "find: 无匹配返回非零" '! find_project_dirs "$POOL/bare" 3 web >/dev/null 2>&1'
check "find: 不存在的根返回非零" '! find_project_dirs "$POOL/nonexistent" 3 web >/dev/null 2>&1'

# ---- find_project_dirs: 创建时间倒序 (web selector 的展示顺序) ----
# 真实 /tmp 是 tmpfs, readdir 恰为插入逆序, 真 find 无法暴露缺失排序
# (新旧代码都会"看起来"是最新在前); 故用受控 find/stat 桩钉住
# "遍历顺序 ≠ 时间顺序", 顺带覆盖 btime 主键与 mtime 回退两条路径。
SORTBIN="$TEST_DIR/sortbin"
mkdir -p "$SORTBIN"
cat >"$SORTBIN/find" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$FAKE_FIND_OUT"
STUB
cat >"$SORTBIN/stat" <<'STUB'
#!/usr/bin/env bash
# 被测代码只用 -c %W (birth) / -c %Y (mtime) 两种形式
fmt="$2"
path="$3"
case "$fmt" in
%W)
    if [ -n "${FAKE_BTIME_FILE:-}" ] && [ -f "$FAKE_BTIME_FILE" ]; then
        awk -F'\t' -v p="$path" '$1==p {print $2; exit}' "$FAKE_BTIME_FILE"
    else
        echo 0
    fi
    ;;
%Y) awk -F'\t' -v p="$path" '$1==p {print $2; exit}' "$FAKE_MTIME_FILE" ;;
*) echo 0 ;;
esac
STUB
chmod +x "$SORTBIN/find" "$SORTBIN/stat"

S="$TEST_DIR/sort-pool"
mkdir -p "$S/p-old" "$S/p-mid" "$S/p-new"
for d in p-old p-mid p-new; do
    printf '{"title":"%s","file":"index.html","type":"web"}' "$d" >"$S/$d/project.json"
done
export FAKE_FIND_OUT="$S/p-mid/project.json"$'\n'"$S/p-old/project.json"$'\n'"$S/p-new/project.json"
export FAKE_MTIME_FILE="$TEST_DIR/mtimes"
# mtime 刻意与下面 A) 的 btime 相反 (old 最新 / new 最旧): 只有真按 btime
# 排序才过, 用 mtime 主键的实现在 A) 会翻车。
printf '%s\t300\n%s\t200\n%s\t100\n' \
    "$S/p-old/project.json" "$S/p-mid/project.json" "$S/p-new/project.json" >"$FAKE_MTIME_FILE"
expected_btime="$S/p-new"$'\n'"$S/p-mid"$'\n'"$S/p-old"
expected_mtime="$S/p-old"$'\n'"$S/p-mid"$'\n'"$S/p-new"

# A) 支持 btime: 主键 %W 生效 (mtime 顺序与 btime 相反, 两者可区分)
export FAKE_BTIME_FILE="$TEST_DIR/btimes"
printf '%s\t100\n%s\t200\n%s\t300\n' \
    "$S/p-old/project.json" "$S/p-mid/project.json" "$S/p-new/project.json" >"$FAKE_BTIME_FILE"
sorted=$(PATH="$SORTBIN:$PATH" find_project_dirs "$S" 3 web 2>/dev/null)
check "find: btime 创建时间倒序 (与遍历顺序无关)" '[ "$sorted" = "$expected_btime" ]'

# B) 无 btime (stat %W=0): 回退 mtime (此时顺序与 A 相反)
unset FAKE_BTIME_FILE
sorted=$(PATH="$SORTBIN:$PATH" find_project_dirs "$S" 3 web 2>/dev/null)
check "find: 无 btime 回退 mtime 倒序" '[ "$sorted" = "$expected_mtime" ]'

# C) 单条 btime 缺失 (awk 无输出) 也逐条回退 mtime; 期望序同时区别于
#    纯 btime (A) 和纯 mtime (B), 缺回退会得到 new/mid/old。
FAKE_BTIME_FILE="$TEST_DIR/btimes-partial"
export FAKE_BTIME_FILE
printf '%s\t500\n' "$S/p-new/project.json" >"$FAKE_BTIME_FILE"
expected_partial="$S/p-new"$'\n'"$S/p-old"$'\n'"$S/p-mid"
sorted=$(PATH="$SORTBIN:$PATH" find_project_dirs "$S" 3 web 2>/dev/null)
check "find: 单条 btime 缺失回退 mtime" '[ "$sorted" = "$expected_partial" ]'
unset FAKE_BTIME_FILE

exit "$fail"
