#!/usr/bin/env bash
# 托盘图标渲染: Nerd Font 字形 + 前景色 → hicolor 图标主题里的 PNG。
#
#   tray_icon <glyph> <color>   # stdout: 图标名 (dwm-tray-<hash>); 失败返回 1
#
# 为什么不用文件路径: yad 的 `icon:` 命令只接受图标主题名, 传路径会静默退化成
# yad 自己的应用图标 (实测); 文件路径只在启动参数 `--image=` 里有效, 而我们的
# 颜色是运行时变的, 不能靠重启进程换图 (会打乱托盘顺序)。
# 为什么必须给 ttf 路径: ImageMagick 不认 fontconfig family 名 (实测
# `-font 'CaskaydiaCove Nerd Font'` 会静默画出空图), 必须用 fc-match 取 file。
# 为什么装进 hicolor: 它在所有 GTK 主题的继承链里, 按名字一定能解析到。
# 新增文件后必须刷新图标缓存, 否则 GTK 的目录索引里没有它 (实测不刷新会显示
# image-missing 的禁止图标)。缓存键包含 glyph/颜色/字号/画布/字体路径。

TRAY_ICON_THEME_DIR=${TRAY_ICON_THEME_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/icons/hicolor}
TRAY_ICON_SUBDIR=${TRAY_ICON_SUBDIR:-32x32/apps}
TRAY_ICON_PREFIX=${TRAY_ICON_PREFIX:-dwm-tray}
TRAY_FONT_SIZE=${TRAY_FONT_SIZE:-20}
TRAY_CANVAS=${TRAY_CANVAS:-32}

tray_icon() {
    local glyph=$1 color=$2
    local font=${TRAY_FONT:-}
    local magick=${TRAY_MAGICK:-magick}

    if [ -z "$font" ]; then
        font=$(fc-match -f '%{file}' 'CaskaydiaCove Nerd Font' 2>/dev/null) || return 1
    fi
    [ -f "$font" ] || return 1

    local key name dir out tmp
    key=$(printf '%s|%s|%s|%s|%s' "$glyph" "$color" "$TRAY_FONT_SIZE" "$TRAY_CANVAS" "$font" |
        md5sum | cut -d' ' -f1)
    name="$TRAY_ICON_PREFIX-$key"
    dir="$TRAY_ICON_THEME_DIR/$TRAY_ICON_SUBDIR"
    out="$dir/$name.png"

    if [ ! -f "$out" ]; then
        mkdir -p "$dir" || return 1
        tmp="$out.tmp.$$"
        if ! "$magick" -background none -fill "$color" -font "$font" \
            -pointsize "$TRAY_FONT_SIZE" label:"$glyph" \
            -gravity center -background none -extent "${TRAY_CANVAS}x${TRAY_CANVAS}" \
            "png:$tmp" 2>/dev/null; then
            rm -f "$tmp"
            return 1
        fi
        # 空文件 (字体缺字形时 magick 也可能成功) 视为失败, 不污染缓存
        [ -s "$tmp" ] || {
            rm -f "$tmp"
            return 1
        }
        mv -f "$tmp" "$out" || {
            rm -f "$tmp"
            return 1
        }
        # GTK 不刷新缓存就看不见新文件; 失败不阻断 (可能是只读 HOME)
        "${TRAY_ICON_CACHE_BIN:-gtk-update-icon-cache}" -f -t "$TRAY_ICON_THEME_DIR" >/dev/null 2>&1 || true
    fi
    printf '%s\n' "$name"
}
