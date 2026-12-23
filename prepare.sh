#!/usr/bin/env bash
# prepare.sh — 安装本仓库的外部依赖并复制自带字体 (Arch Linux)
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FONT_SRC="$REPO_DIR/rofi/fonts"
FONT_DST="${XDG_DATA_HOME:-$HOME/.local/share}/fonts"

REQUIRED_PKGS=(
    # 系统工具
    bc curl file fontconfig gettext jq procps-ng
    # X11 / 桌面
    rofi kitty xdotool wmctrl
    xorg-setxkbmap xorg-xrandr xorg-xrdb xorg-xset xorg-xsetroot
    picom xsettingsd dconf glib2 xss-lock autorandr
    archlinux-wallpaper rofi-emoji xcolor
    flameshot xclip nsxiv slop
    # 通知 / 音频 / 亮度
    dunst libnotify acpi alsa-utils libpulse brightnessctl ddcutil
    # 媒体 / 表单
    ffmpeg mpv imagemagick yad
    # dwm-tray.py (PyGObject + GTK3 + librsvg)
    python python-gobject python-cairo gtk3 librsvg
    # 其它工具依赖
    sqlite xdg-utils xdg-dbus-proxy
    # 字体
    ttf-jetbrains-mono-nerd ttf-iosevka-nerd noto-fonts-cjk
)

CUSTOM_CMDS=(dwm xwallpaper snixembed i3lock)

if ! command -v pacman >/dev/null 2>&1; then
    echo "[prepare] Arch Linux is required (pacman not found)" >&2
    exit 1
fi

missing=()
for pkg in "${REQUIRED_PKGS[@]}"; do
    pacman -Q "$pkg" >/dev/null 2>&1 || missing+=("$pkg")
done

if ((${#missing[@]})); then
    echo "[prepare] installing ${#missing[@]} official package(s): ${missing[*]}"
    if ((EUID == 0)); then
        pacman -S --needed --noconfirm "${missing[@]}"
    else
        sudo pacman -S --needed --noconfirm "${missing[@]}"
    fi
else
    echo "[prepare] official packages: ok"
fi

status=0

mkdir -p "$FONT_DST"
for font in "$FONT_SRC"/*; do
    [[ -f $font ]] || continue
    install -m 0644 "$font" "$FONT_DST/$(basename "$font")"
done
if command -v fc-cache >/dev/null 2>&1; then
    fc-cache -f "$FONT_DST" >/dev/null 2>&1
fi

missing_custom=()
for cmd in "${CUSTOM_CMDS[@]}"; do
    command -v "$cmd" >/dev/null 2>&1 || missing_custom+=("$cmd")
done

if ((${#missing_custom[@]})); then
    echo "[prepare] missing custom command(s): ${missing_custom[*]}" >&2
    echo "[prepare] build them from source and add to PATH (i3lock: GitHub BYT0723/i3lock-color fork; see README T3)" >&2
    status=1
else
    echo "[prepare] custom commands: ok"
fi

exit "$status"
