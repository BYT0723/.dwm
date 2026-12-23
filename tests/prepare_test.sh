#!/usr/bin/env bash
# prepare.sh 回归测试:
#   A. 所需包都在 + 自定义命令齐全 → 不装包, 字体复制到 XDG 目录, 重复运行幂等
#   B. 缺官方包 → 只装缺失的官方包, 包名正确且不把自定义/可选依赖传给 pacman
#   C. 缺 i3lock → 按自定义源码依赖报错 (i3lock-color 是 GitHub fork, 不走 AUR)
#   D. 缺自定义命令 (dwm/xwallpaper/snixembed) → 报出名称并非零退出
#   E. 非 Arch / 缺 pacman → 报错退出
#
# 运行: bash tests/prepare_test.sh

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT/prepare.sh"
BASH_BIN="$(command -v bash)"

pass=0
fail=0
ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$1"; }
no() { fail=$((fail + 1)); printf '  FAIL %s\n' "$1"; }
check() { if eval "$2"; then ok "$1"; else no "$1"; fi; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/bin"
mkdir -p "$BIN"

export LOG="$TMP/log"
export MISSING_PKGS="$TMP/missing"
export HOME="$TMP/home"
export XDG_DATA_HOME="$TMP/home/.local/share"

cat >"$BIN/pacman" <<'EOF'
#!/bin/bash
printf 'pacman %s\n' "$*" >>"$LOG"
case "${1:-}" in
    -Q)
        if grep -Fxq "${2:-}" "$MISSING_PKGS"; then exit 1; fi
        exit 0
        ;;
    -S)
        shift
        rc=0
        for arg in "$@"; do
            case "$arg" in
                --*) continue ;;
            esac
            if [[ ${PACMAN_S_FAIL:-0} == 1 ]]; then rc=1; break; fi
            grep -Fxv "$arg" "$MISSING_PKGS" >"$MISSING_PKGS.tmp" || true
            mv "$MISSING_PKGS.tmp" "$MISSING_PKGS"
        done
        exit "$rc"
        ;;
esac
exit 0
EOF

cat >"$BIN/sudo" <<'EOF'
#!/bin/bash
printf 'sudo %s\n' "$*" >>"$LOG"
exec "$@"
EOF

cat >"$BIN/paru" <<'EOF'
#!/bin/bash
printf 'paru %s\n' "$*" >>"$LOG"
exit 0
EOF

cat >"$BIN/yay" <<'EOF'
#!/bin/bash
printf 'yay %s\n' "$*" >>"$LOG"
exit 0
EOF

cat >"$BIN/fc-cache" <<'EOF'
#!/bin/bash
printf 'fc-cache %s\n' "$*" >>"$LOG"
EOF

chmod +x "$BIN"/*
for cmd in dirname basename install mkdir grep mv; do
    ln -sf "$(command -v "$cmd")" "$BIN/$cmd"
done

make_cmd() {
    printf '#!/bin/bash\nexit 0\n' >"$BIN/$1"
    chmod +x "$BIN/$1"
}

reset() {
    unset PACMAN_S_FAIL
    : >"$LOG"
    : >"$MISSING_PKGS"
    rm -rf "$HOME"
    mkdir -p "$HOME"
    make_cmd i3lock
    make_cmd xwallpaper
    make_cmd snixembed
    make_cmd dwm
}

run_prepare() {
    PATH="$BIN" "$BASH_BIN" "$SCRIPT" >"$TMP/out" 2>&1
    RC=$?
}

has_token() { [[ " $1 " == *" $2 "* ]]; }

echo "A. 全部已安装 + 自定义命令齐全"
reset
run_prepare
check "A1 退出码 0" '[[ $RC -eq 0 ]]'
check "A2 不调用 pacman -S" '! grep -q "^pacman -S" "$LOG"'
check "A3 不调用 AUR helper" '! grep -qE "^(paru|yay) " "$LOG"'
check "A4 rofi/fonts 复制到 XDG_DATA_HOME/fonts" '[[ -f $XDG_DATA_HOME/fonts/JetBrains-Mono-Nerd-Font-Complete.ttf && -f $XDG_DATA_HOME/fonts/Iosevka-Nerd-Font-Complete.ttf && -f $XDG_DATA_HOME/fonts/GrapeNuts-Regular.ttf && -f $XDG_DATA_HOME/fonts/Icomoon-Feather.ttf ]]'
check "A5 字体内容与仓库一致" 'cmp -s "$ROOT/rofi/fonts/JetBrains-Mono-Nerd-Font-Complete.ttf" "$XDG_DATA_HOME/fonts/JetBrains-Mono-Nerd-Font-Complete.ttf"'
check "A6 调用 fc-cache 刷新字体缓存" 'grep -q "^fc-cache " "$LOG"'
: >"$LOG"
run_prepare
check "A7 重复运行仍成功" '[[ $RC -eq 0 ]]'
check "A8 重复运行不重复安装" '! grep -qE "^(pacman -S|paru |yay )" "$LOG"'

echo "B. 缺官方包只装缺失项"
reset
printf '%s\n' jq rofi python-gobject gtk3 librsvg xorg-xset xorg-xsetroot xorg-xrdb xorg-xrandr xorg-setxkbmap libpulse xdg-utils sqlite archlinux-wallpaper rofi-emoji ttf-jetbrains-mono-nerd ttf-iosevka-nerd noto-fonts-cjk imagemagick fontconfig >"$MISSING_PKGS"
run_prepare
check "B1 退出码 0" '[[ $RC -eq 0 ]]'
line=$(grep '^sudo pacman -S ' "$LOG" | tail -n 1)
check "B2 经 sudo pacman 安装" '[[ -n $line ]]'
check "B3 带 --needed --noconfirm" '[[ $line == *"--needed --noconfirm"* ]]'
for pkg in jq rofi python-gobject gtk3 librsvg xorg-xset xorg-xsetroot xorg-xrdb xorg-xrandr xorg-setxkbmap libpulse xdg-utils sqlite archlinux-wallpaper rofi-emoji ttf-jetbrains-mono-nerd ttf-iosevka-nerd noto-fonts-cjk imagemagick fontconfig; do
    check "B3 安装 $pkg" 'has_token "$line" "$pkg"'
done
check "B4 不把自定义命令当包安装" '! has_token "$line" xwallpaper && ! has_token "$line" snixembed && ! has_token "$line" dwm'
check "B5 不把旧错误包名传给 pacman" '! has_token "$line" xrandr && ! has_token "$line" setxkbmap'
check "B6 不装可选/feature 包" '! has_token "$line" docker && ! has_token "$line" mpd && ! has_token "$line" networkmanager'
check "B7 只装缺失项 (已装的不在列表)" '! has_token "$line" kitty && ! has_token "$line" dunst'
check "B8 不调用任何 AUR helper" '! grep -qE "^(paru|yay) " "$LOG"'
reset
printf 'jq\n' >"$MISSING_PKGS"
export PACMAN_S_FAIL=1
run_prepare
unset PACMAN_S_FAIL
check "B9 pacman 安装失败时非零退出" '[[ $RC -ne 0 ]]'

echo "C. 缺 i3lock → 按自定义源码依赖报错 (不装 AUR)"
reset
rm -f "$BIN/i3lock"
run_prepare
check "C1 非零退出" '[[ $RC -ne 0 ]]'
check "C2 报 missing i3lock" 'grep -qE "missing.*i3lock|i3lock.*missing" "$TMP/out"'
check "C3 不调用 paru/yay" '! grep -qE "^(paru|yay) " "$LOG"'
check "C4 不通过 pacman 安装 i3lock" '! grep -qE "^pacman -S .*i3lock" "$LOG"'
check "C5 报错后仍复制字体" '[[ -f $XDG_DATA_HOME/fonts/JetBrains-Mono-Nerd-Font-Complete.ttf ]]'

echo "D. 缺自定义命令"
reset
rm -f "$BIN/xwallpaper" "$BIN/dwm"
run_prepare
check "D1 非零退出" '[[ $RC -ne 0 ]]'
check "D2 报 xwallpaper" 'grep -qE "missing.*xwallpaper|xwallpaper.*missing" "$TMP/out"'
check "D3 报 dwm" 'grep -qE "missing.*dwm|dwm.*missing" "$TMP/out"'
check "D4 已存在的 snixembed 不报" '! grep -q "snixembed" "$TMP/out"'

echo "E. 非 Arch 环境"
reset
NO_PACMAN="$TMP/nopacman"
mkdir -p "$NO_PACMAN"
for cmd in dirname basename install mkdir; do
    ln -sf "$(command -v "$cmd")" "$NO_PACMAN/$cmd"
done
PATH="$NO_PACMAN" "$BASH_BIN" "$SCRIPT" >"$TMP/out" 2>&1
RC=$?
check "E1 缺 pacman 非零退出" '[[ $RC -ne 0 ]]'
check "E2 提示 Arch/pacman" 'grep -qiE "Arch|pacman" "$TMP/out"'

printf '\n%d passed, %d failed\n' "$pass" "$fail"
((fail == 0))
