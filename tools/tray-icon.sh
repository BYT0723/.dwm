#!/usr/bin/env bash
# 托盘图标渲染: 图标源 + 前景色 → hicolor 图标主题里的 PNG。
#
#   tray_icon <src> <color>   # stdout: 图标名 (dwm-tray-<hash>); 失败返回 1
#   <src> = <文件路径> | raw:<文件路径> | glyph:<字形>
#
# 为什么还要装进 hicolor: yad 的 `icon:` 命令只接受图标主题名, 传路径会静默退化
# 成 yad 自己的应用图标 (实测); 文件路径只在启动参数 `--image=` 里有效, 而我们的
# 颜色是运行时变的, 不能靠重启进程换图 (会打乱托盘顺序)。hicolor 在所有 GTK
# 主题的继承链里, 按名字一定能解析到。
# 染色规则: 默认一律 colorize 成状态色 (icon-theme 的图不保证声明 currentColor,
# 靠图纸判断会漏); `raw:` 前缀的源 (彩色品牌稿, 如 dae/sing-box 的 logo) 原样渲染,
# 颜色参数不参与缓存键。状态色编码: 黄=未读/挂起, 红=录制, 蓝=播放。
# glyph: 源给没有合适单色图的项留的后路 (mpd 用 Nerd Font 音符): 用 magick label
# 按 TRAY_GLYPH_RATIO (画布高百分比, 缺省 80) 画进画布, 必须给 ttf 路径
# (ImageMagick 不认 fontconfig family 名, 会静默画出空图), 故走 fc-match 取 file。
# 为什么按尺寸各渲染一份: GtkStatusIcon 按 tray 的 _NET_SYSTEM_TRAY_ICON_SIZE 取图
# (dwm 未设 → GTK 默认 16px)。矢量源直接渲染到目标尺寸比 32px 缩到 16px 清晰,
# 所以 16x16 与 32x32 各写一份; 文件名相同, GTK 按需要的尺寸挑目录。
# 新增文件后必须刷新图标缓存, 否则 GTK 的目录索引里没有它 (实测不刷新会显示
# image-missing 的禁止图标)。缓存键含 源(含 mtime)/颜色/尺寸集合/字体。

TRAY_ICON_THEME_DIR=${TRAY_ICON_THEME_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/icons/hicolor}
TRAY_ICON_PREFIX=${TRAY_ICON_PREFIX:-dwm-tray}
TRAY_ICON_SIZES=${TRAY_ICON_SIZES:-16 32}
TRAY_GLYPH_RATIO=${TRAY_GLYPH_RATIO:-80}

tray_icon() {
    local src=$1 color=$2
    local magick=${TRAY_MAGICK:-magick}
    local glyph="" font="" key name dir out tmp size wrote=0 paint=$color

    if [[ $src == glyph:* ]]; then
        glyph=${src#glyph:}
        font=${TRAY_FONT:-}
        if [ -z "$font" ]; then
            font=$(fc-match -f '%{file}' 'CaskaydiaCove Nerd Font' 2>/dev/null) || return 1
        fi
        [ -f "$font" ] || return 1
        key=$(printf '%s|%s|%s|%s|%s' "$glyph" "$color" "$TRAY_GLYPH_RATIO" "$TRAY_ICON_SIZES" "$font" |
            md5sum | cut -d' ' -f1)
    else
        if [[ $src == raw:* ]]; then
            src=${src#raw:}
            paint=raw
        fi
        [ -f "$src" ] || return 1
        key=$(printf '%s|%s|%s|%s' "$src" "$(stat -c '%Y' "$src" 2>/dev/null)" "$paint" "$TRAY_ICON_SIZES" |
            md5sum | cut -d' ' -f1)
    fi
    name="$TRAY_ICON_PREFIX-$key"

    for size in $TRAY_ICON_SIZES; do
        dir="$TRAY_ICON_THEME_DIR/${size}x${size}/apps"
        out="$dir/$name.png"
        if [ -f "$out" ]; then
            continue
        fi
        mkdir -p "$dir" || return 1
        tmp="$out.tmp.$$"
        if [ -n "$glyph" ]; then
            if ! "$magick" -background none -fill "$color" -font "$font" \
                -pointsize "$((size * TRAY_GLYPH_RATIO / 100))" label:"$glyph" \
                -gravity center -background none -extent "${size}x${size}" "png:$tmp" 2>/dev/null; then
                rm -f "$tmp"
                return 1
            fi
        else
            # 染色: -colorize 100 只改 RGB 保留 alpha (形状成为剪影); raw: 直接缩放
            local tint_args=()
            [ "$paint" = raw ] || tint_args=(-fill "$color" -colorize 100)
            if ! "$magick" -background none "$src" -resize "${size}x${size}" \
                "${tint_args[@]}" "png:$tmp" 2>/dev/null; then
                rm -f "$tmp"
                return 1
            fi
        fi
        # 空文件 (源图渲染不出任何不透明像素) 视为失败, 不污染缓存
        [ -s "$tmp" ] || {
            rm -f "$tmp"
            return 1
        }
        mv -f "$tmp" "$out" || {
            rm -f "$tmp"
            return 1
        }
        wrote=1
    done

    if ((wrote)); then
        # GTK 不刷新缓存就看不见新文件; 失败不阻断 (可能是只读 HOME)
        "${TRAY_ICON_CACHE_BIN:-gtk-update-icon-cache}" -f -t "$TRAY_ICON_THEME_DIR" >/dev/null 2>&1 || true
    fi
    printf '%s\n' "$name"
}
