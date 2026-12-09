#!/usr/bin/env /bin/bash

ROFI_DIR="$(dirname "$(dirname "${BASH_SOURCE[0]}")")"

MODULE_THEME="$ROFI_DIR/applets/type-2/style-3.rasi"
SUBMENU_THEME="$ROFI_DIR/applets/type-1/style-2.rasi"
SUBMENU_WIDTH=400
MODULE_WIDTH=800
MODULE_SEARCH_BAR=false

source "$(dirname "${BASH_SOURCE[0]}")"/util.sh
source "$(dirname "${BASH_SOURCE[0]}")"/lib-module.sh

# cover 文件校验: 非空且 MIME 为 image/* (空/损坏文件视为无效)
_cover_valid() { # file
    [[ -s "$1" ]] && [[ "$(file -b --mime-type "$1" 2>/dev/null)" == image/* ]]
}

# 单次 readpicture 请求 → 响应写入 outfile (nc 优先, bash /dev/tcp fallback)
# -q0 而非 -q1: nc 在 stdin EOF 后须等 N 秒才退出, MPD 收到 close 不主动断连,
# -q1 让每块白白多等 1s (fetch_cover 分块拉取时 N 块 ≈ N 秒; 实测 30KB 封面 4 块 4.1s → 88ms)
_mpd_readpicture() { # uri offset outfile
    local uri="$1" offset="$2" outfile="$3"
    local host="${MPD_HOST:-127.0.0.1}" port="${MPD_PORT:-6600}"
    if command -v nc >/dev/null 2>&1; then
        { printf 'readpicture "%s" %s\nclose\n' "$uri" "$offset"; } |
            timeout 5 nc -q0 "$host" "$port" >"$outfile" 2>/dev/null
    else
        exec 3<>"/dev/tcp/$host/$port" || return 1
        printf 'readpicture "%s" %s\nclose\n' "$uri" "$offset" >&3
        cat <&3 >"$outfile"
        exec 3<&-
    fi
}

# 分块拉取当前歌曲内嵌封面 → out (offset 递增拼接), 成功返回 0
fetch_cover() { # uri outfile
    local uri="$1" out="$2"
    local tmpd size="" offset=0 bin off
    tmpd="$(mktemp -d)" || return 1
    : >"$out"
    while true; do
        _mpd_readpicture "$uri" "$offset" "$tmpd/c" || break
        [[ -z "$size" ]] && size=$(grep -ao 'size: [0-9]*' "$tmpd/c" | head -1 | cut -d' ' -f2)
        bin=$(grep -ao 'binary: [0-9]*' "$tmpd/c" | tail -1 | cut -d' ' -f2)
        [[ "$bin" =~ ^[0-9]+$ ]] && [[ "$bin" -gt 0 ]] || break
        off=$(grep -abo 'binary:' "$tmpd/c" | tail -1 | cut -d: -f1)
        # bs=1 逐字节 skip+拷贝 O(n) 字节级 syscall, 大封面累积 O(n²) 极慢; iflag=skip_bytes,count_bytes 精确 seek+块拷贝
        dd if="$tmpd/c" iflag=skip_bytes,count_bytes bs=4096 \
            skip=$((off + 8 + ${#bin} + 1)) count="$bin" >>"$out" 2>/dev/null
        offset=$((offset + bin))
        [[ "$offset" -ge "$size" ]] && break
        [[ "$offset" -gt 5000000 ]] && break
    done
    rm -rf "$tmpd"
    if [[ "$size" =~ ^[0-9]+$ ]] && [[ "$size" -gt 0 ]] &&
        [[ "$(wc -c <"$out" 2>/dev/null)" -ge "$size" ]] &&
        _cover_valid "$out"; then
        return 0
    fi
    rm -f "$out"
    return 1
}

if ! command -v mpc &>/dev/null; then
    notify-send -c tools -i dialog-error "MPD" "mpc not found. Please install mpc"
    exit 1
fi

# 有桥时切歌通知由 MPRIS 客户端负责, 无需手动 notify;
# 未安装 mpdris2-rs 时无桥接管, 回退到手动 notify (否则切歌静默)
_have_mpris() { command -v mpdris2-rs >/dev/null 2>&1; }

# Lyrics 开关: 走公开的 Config D-Bus 服务 (无 CLI);
# OSD 与桌面滚动歌词是两个独立 key, 应用会即时隐藏/重建对应窗口
OSD_CONFIG_SERVICE=org.osdlyrics.Config
OSD_CONFIG_PATH=/org/osdlyrics/Config
OSD_CONFIG_IFACE=org.osdlyrics.Config
LYRIC_KEY_OSD=General/display-mode-osd
LYRIC_KEY_SCROLL=General/display-mode-scroll

# osdlyrics 0.6.1 没有「指定播放器」的接口: daemon 启动时遍历各 PlayerProxy 的
# ListActivePlayers(), 取第一个能连上的 MPRIS2 名字。Firefox/WebKit 的 MPRIS 名字
# 常排在 org.mpris.MediaPlayer2.mpd 前面, 于是歌词一直跟着浏览器走; busctl 也没有
# SetCurrentPlayer 可调。
# 这里用 xdg-dbus-proxy 给 Mpris2 代理一个过滤视图 (只放 MPD + DBus), 并让它
# 把 org.osdlyrics.PlayerProxy.Mpris2 抢到自己名下: daemon 只能从 Mpris2 代理
# 看到 mpd; GUI/Config/托盘仍留在真实 session bus 上。
OSD_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp}/dwm"
OSD_MPRIS2_PROXY=org.osdlyrics.PlayerProxy.Mpris2
OSD_MPRIS2_SCRIPT=/usr/lib/osdlyrics/players/mpris2/mpris2.py

_osd_running() { pgrep -x osdlyrics >/dev/null 2>&1; }

_lyric_key() { # osd|scroll
    case "$1" in
    osd) printf '%s' "$LYRIC_KEY_OSD" ;;
    scroll) printf '%s' "$LYRIC_KEY_SCROLL" ;;
    *) return 1 ;;
    esac
}

_lyric_on() { # osd|scroll
    _osd_running || return 1
    local key state
    key=$(_lyric_key "$1") || return 1
    state=$(busctl --user call --timeout=1 \
        "$OSD_CONFIG_SERVICE" "$OSD_CONFIG_PATH" "$OSD_CONFIG_IFACE" \
        GetBool s "$key" 2>/dev/null)
    [[ "$state" == "b true" ]]
}

_lyric_set() { # osd|scroll true|false
    local key
    key=$(_lyric_key "$1") || return 1
    busctl --user call --timeout=1 \
        "$OSD_CONFIG_SERVICE" "$OSD_CONFIG_PATH" "$OSD_CONFIG_IFACE" \
        SetBool sb "$key" "$2" >/dev/null 2>&1
}

# 兼容旧调用/测试
_osd_on() { _lyric_on osd; }
_osd_set() { _lyric_set osd "$1"; }

# 当前 daemon 连的是不是 mpd (只在 osdlyrics 已运行时调用, 避免激活 daemon)
_osd_player_is_mpd() {
    busctl --user call --timeout=1 \
        org.osdlyrics.Daemon /org/osdlyrics/Player \
        org.osdlyrics.Player GetCurrentPlayer 2>/dev/null |
        grep -qi '"name" s "mpd"'
}

# 启动「过滤 Mpris2 代理 + osdlyrics」。失败时调用方回退到普通启动。
# 代理必须在 daemon 之前占住 org.osdlyrics.PlayerProxy.Mpris2, 否则 daemon 会
# 激活系统自带的 Mpris2 代理 (能看到 Firefox)。
_osd_start_filtered() {
    command -v xdg-dbus-proxy >/dev/null 2>&1 || return 1
    [[ -f "$OSD_MPRIS2_SCRIPT" ]] || return 1
    mkdir -p "$OSD_RUNTIME_DIR" 2>/dev/null || return 1
    chmod 700 "$OSD_RUNTIME_DIR" 2>/dev/null

    local sock="$OSD_RUNTIME_DIR/osdlyrics-mpris2.$$.sock"
    local real="${DBUS_SESSION_BUS_ADDRESS:-unix:path=$XDG_RUNTIME_DIR/bus}"
    local i p
    rm -f "$sock" 2>/dev/null
    # 清理硬杀/异常退出残留的 Mpris2 代理 + xdg-dbus-proxy + socket
    pkill -f "/usr/bin/python3 $OSD_MPRIS2_SCRIPT" 2>/dev/null
    for p in $(pgrep -f "^xdg-dbus-proxy .*$OSD_RUNTIME_DIR/osdlyrics-mpris2\." 2>/dev/null); do
        kill "$p" 2>/dev/null
    done
    rm -f "$OSD_RUNTIME_DIR"/osdlyrics-mpris2.*.sock 2>/dev/null
    for ((i = 0; i < 10; i++)); do
        busctl --user --auto-start=no status "$OSD_MPRIS2_PROXY" >/dev/null 2>&1 || break
        sleep 0.1
    done

    # $1=真实 session bus 地址 $2=过滤代理 socket $3=Mpris2 代理脚本
    setsid -f bash -c '
        xdg-dbus-proxy "$1" "$2" --filter \
            --talk=org.freedesktop.DBus \
            --talk=org.mpris.MediaPlayer2.mpd \
            --own=org.osdlyrics.PlayerProxy.Mpris2 >/dev/null 2>&1 &
        proxy_pid=$!
        DBUS_SESSION_BUS_ADDRESS="unix:path=$2" /usr/bin/python3 "$3" -w "" \
            >/dev/null 2>&1 &
        mpris_pid=$!
        for _ in 1 2 3 4 5 6 7 8 9 10; do
            busctl --user --auto-start=no status org.osdlyrics.PlayerProxy.Mpris2 \
                >/dev/null 2>&1 && break
            sleep 0.1
        done
        osdlyrics >/dev/null 2>&1
        kill "$mpris_pid" "$proxy_pid" 2>/dev/null
        rm -f "$2"
    ' _ "$real" "$sock" "$OSD_MPRIS2_SCRIPT"
    return 0
}

# 关掉旧实例, 并等 Daemon/Mpris2 代理名释放 (supervisor 会收掉代理; 兜底 pkill)
_osd_stop() {
    local i
    # 先让旧 daemon 退出, 避免新 GUI 连回仍连着 Firefox 的旧实例
    busctl --user --auto-start=no status org.osdlyrics.Daemon >/dev/null 2>&1 &&
        busctl --user call --timeout=1 org.osdlyrics.Daemon /org/osdlyrics/Daemon \
            org.osdlyrics.Daemon Quit >/dev/null 2>&1
    pkill -x osdlyrics 2>/dev/null
    for ((i = 0; i < 30; i++)); do
        pgrep -x osdlyrics >/dev/null 2>&1 || break
        sleep 0.1
    done
    pkill -9 -x osdlyrics 2>/dev/null
    for ((i = 0; i < 30; i++)); do
        busctl --user --auto-start=no status org.osdlyrics.Daemon >/dev/null 2>&1 || break
        sleep 0.1
    done
    for ((i = 0; i < 30; i++)); do
        busctl --user --auto-start=no status "$OSD_MPRIS2_PROXY" >/dev/null 2>&1 || break
        sleep 0.1
    done
    pkill -f "/usr/bin/python3 $OSD_MPRIS2_SCRIPT" 2>/dev/null
    return 0
}

# 单独启动的 Config 服务会随 Daemon bus name 消失而退出: 冷启动时若先 SetBool,
# 方法返回成功, 但 1s 保存定时器触发前进程已退出 → 值丢失 (第一次 toggle 只启动应用)。
# 所以拉起 osdlyrics 后先等 Daemon 就绪再写 (实测 ~300ms, 上限 5s)。
_osd_wait_daemon() {
    local i
    for ((i = 0; i < 50; i++)); do
        busctl --user --timeout=1 status org.osdlyrics.Daemon >/dev/null 2>&1 && return 0
        sleep 0.1
    done
    return 1
}

# mpdris2-rs 通知模板 — repo 即配置源, 由 _mpris_override_action 生成 systemd drop-in
# (service 本身不含参数, ~/.config/systemd 也不在备份范围; 生成物由本脚本重建)。
# 占位符: %state% %title% %artist% %album% %album_artist% %elapsed% %duration% %empty% 等;
# 正文用 \n 换行。改完下次打开本菜单即生效 (内容变了才 restart)。
MPDRIS2_NOTIFY_ARGS=(
    --no-notification
    --notification-summary "%state%"
    --notification-summary-paused "%state%"
    --notification-body "<b>%title%</b>\n%artist%\n%album%\n%empty%"
    --notification-body-paused "<b>%title%</b>\n%artist%\n%album%\n%empty%"
)

# 生成/更新用户级 drop-in, 输出 systemctl 动作 (start|restart)。
# 模板没变 → start (幂等, 不打断正在运行的桥); 变了 → daemon-reload 后 restart。
# unit 里 % 是 specifier, 写入时必须转义成 %%; 数组里仍写单 % 便于阅读。
# MPDRIS2_NOTIFY_ARGS 同时支持带值 flag (成对: --xxx "value") 与裸 boolean flag
# (单个: --no-notification/-n/-v/-V 等)。裸 flag 按"下一个元素缺失或仍以 - 开头"判定,
# 避免 i+=2 固定步长把后半数组整体错位并在尾部产生 "" 空参数 (mpdris2-rs 遇空直接
# Unrecognized argument 退出 1, systemd 反复重启直至 start-limit-hit)。
_mpris_override_action() {
    local dir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/mpdris2-rs.service.d"
    local file="$dir/override.conf"
    local cmdline="ExecStart=/usr/bin/mpdris2-rs"
    local want flag val i n
    n=${#MPDRIS2_NOTIFY_ARGS[@]}
    for ((i = 0; i < n; )); do
        flag="${MPDRIS2_NOTIFY_ARGS[i]}"
        if ((i + 1 >= n)) || [[ "${MPDRIS2_NOTIFY_ARGS[i + 1]}" == -* ]]; then
            cmdline+=" $flag"
            ((i++))
            continue
        fi
        val="${MPDRIS2_NOTIFY_ARGS[i + 1]}"
        val="${val//$'\n'/\\n}" # 真实换行会破坏 unit 单行语法
        val="${val//\"/\\\"}"   # unit 双引号内需转义
        val="${val//%/%%}"      # systemd specifier 转义
        cmdline+=" $flag \"$val\""
        ((i += 2))
    done
    want=$'[Service]\nExecStart=\n'"$cmdline"
    if [[ -f "$file" && "$(<"$file")" == "$want" ]]; then
        printf 'start'
        return
    fi
    # 写失败按未变处理: 继续用现有/默认配置, 不因生成配置挡住菜单
    mkdir -p "$dir" 2>/dev/null &&
        printf '%s\n' "$want" >"$file" 2>/dev/null || {
            printf 'start'
            return
        }
    systemctl --user daemon-reload >/dev/null 2>&1
    printf 'restart'
}

# MPRIS 桥: MPD 就绪后确保 mpdris2-rs 在运行 (systemd user service);
# 未安装只通知不中断 (菜单照常打开)
_ensure_mpris_bridge() {
    if ! _have_mpris; then
        notify-send -c tools -i dialog-error "MPRIS" "mpdris2-rs not found. Please install mpdris2-rs"
        return 0
    fi
    systemctl --user "$(_mpris_override_action)" mpdris2-rs.service >/dev/null 2>&1
}

# ---- 播放模式 (repeat / random / single 四态) ----
# 四态模型: order (repeat off) / list (repeat on) / random (repeat+random) /
# single (repeat+single = 循环当前曲)。repeat 永远最后写, 避免进入 single 时
# 经过 repeat=off + single=on 的瞬态停止。
_play_mode_from_flags() { # repeat random single
    if [[ "$1" != "on" ]]; then
        printf 'order'
    elif [[ "$3" == "on" || "$3" == "once" ]]; then
        printf 'single'
    elif [[ "$2" == "on" ]]; then
        printf 'random'
    else
        printf 'list'
    fi
}

_play_mode_state() {
    _play_mode_from_flags \
        "$(mpc status "%repeat%")" \
        "$(mpc status "%random%")" \
        "$(mpc status "%single%")"
}

_play_mode_icon() { # order|list|random|single
    case "$1" in
    order) printf '󰐑' ;;
    list) printf '\uf0b6' ;;
    random) printf '\uf074' ;;
    single) printf '󰬺' ;;
    esac
}

_set_play_mode() { # order|list|random|single
    case "$1" in
    order)
        mpc -q single off
        mpc -q random off
        mpc -q repeat off
        ;;
    list)
        mpc -q single off
        mpc -q random off
        mpc -q repeat on
        ;;
    random)
        mpc -q single off
        mpc -q random on
        mpc -q repeat on
        ;;
    single)
        mpc -q random off
        mpc -q single on
        mpc -q repeat on
        ;;
    *) return 1 ;;
    esac
}

_play_mode_rows() { # current
    local mode mark icon label
    for mode in order list random single; do
        mark=" "
        [[ "$mode" == "$1" ]] && mark="✓"
        case "$mode" in
        order) icon="󰐑" label="Play in order" ;;
        list) icon=$'\uf0b6' label="Repeat all" ;;
        random) icon=$'\uf074' label="Shuffle" ;;
        single) icon="󰬺" label="Repeat one" ;;
        esac
        printf '%s %s  %s\n' "$mark" "$icon" "$label"
    done
}

handle_play_mode() {
    local state choice
    state=$(_play_mode_state)
    choice=$(_play_mode_rows "$state" |
        MODULE_THEME="$SUBMENU_THEME" MODULE_WIDTH="$SUBMENU_WIDTH" \
            module_sub_rofi "Play Mode" "Current mode")
    case "$choice" in
    *"Play in order"*) _set_play_mode order ;;
    *"Repeat all"*) _set_play_mode list ;;
    *"Shuffle"*) _set_play_mode random ;;
    *"Repeat one"*) _set_play_mode single ;;
    esac
}

# ---- 音量 ----
_volume_percent() { # [raw %volume%]
    local vol="${1:-$(mpc status "%volume%")}"
    vol="${vol//%/}"
    vol="${vol// /}"
    if [[ "$vol" =~ ^-?[0-9]+$ ]]; then
        printf '%s' "$vol"
    else
        printf '%s' "-1"
    fi
}

_volume_level() { # pct
    if (($1 <= 0)); then
        printf '󰖁'
    elif (($1 <= 33)); then
        printf '󰕿'
    elif (($1 <= 66)); then
        printf '󰖀'
    else
        printf '󰕾'
    fi
}

# yad 滑块实时写 MPD 音量; OK 保留, ESC/关闭窗口回滚到打开前的值
handle_volume() {
    local vol orig value yad_fd yad_pid tmpdir fifo status
    vol=$(_volume_percent)
    if [[ ! "$vol" =~ ^[0-9]+$ ]]; then
        notify-send -c tools -i dialog-error "Volume" "MPD volume control is not available"
        return
    fi
    if ! command -v yad >/dev/null 2>&1; then
        notify-send -c tools -i dialog-error "Volume" "yad not found. Please install yad"
        return
    fi
    orig=$vol
    tmpdir=$(mktemp -d) || return
    fifo="$tmpdir/out"
    mkfifo "$fifo" || {
        rm -rf "$tmpdir"
        return
    }
    yad \
        --scale \
        --title="MPD Volume" \
        --text="Volume" \
        --min-value=0 \
        --max-value=100 \
        --value="$vol" \
        --step=1 \
        --print-partial >"$fifo" 2>/dev/null &
    yad_pid=$!
    exec {yad_fd}<"$fifo"
    while IFS= read -r value <&"$yad_fd"; do
        [[ "$value" =~ ^[0-9]+$ ]] && mpc -q volume "$value"
    done
    exec {yad_fd}<&-
    rm -rf "$tmpdir"
    wait "$yad_pid"
    status=$?
    if ((status != 0)); then
        mpc -q volume "$orig"
    fi
}

if ! mpc status &>/dev/null; then
    systemctl --user start mpd.service >/dev/null 2>&1

    if ! mpc status &>/dev/null; then
        notify-send -c tools -i dialog-error "MPD" "Failed to start MPD"
        exit 1
    fi
fi

_ensure_mpris_bridge

status=$(mpc status "%state%")

repeat_state=$(mpc status "%repeat%")
random_state=$(mpc status "%random%")
single_state=$(mpc status "%single%")

get_current_song() {
    local title artist file

    title="$(mpc -f '%title%' current)"
    artist="$(mpc -f '%artist%' current)"

    if [[ -n "$title" && -n "$artist" ]]; then
        printf '%s - %s' "$title" "$artist"
        return
    fi

    if [[ -n "$title" ]]; then
        printf '%s' "$title"
        return
    fi

    if [[ -n "$artist" ]]; then
        printf '%s' "$artist"
        return
    fi

    file="$(mpc -f '%file%' current)"
    file="${file##*/}"
    printf '%s' "${file%.*}"
}

song=$(get_current_song)
MODULE_NAME=" ${song:0:30}"
MODULE_MESG="$(mpc status "%currenttime%/%totaltime%  墳 %volume%")"

# 封面: 从 MPD 拉取当前歌曲内嵌图 → icon-cover 注入 (icon widget size 强制 1:1)
# cache 命中直接用封面; 未命中同步拉取 (fetch_cover 已优化 ~50ms), 失败回退默认图
MODULE_THEME_STR=()
song_file=$(mpc -f '%file%' current | head -1)
if [[ -n "$song_file" ]]; then
    cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/dwm/mpd-cover"
    mkdir -p "$cache_dir" 2>/dev/null
    uri_hash=$(printf '%s' "$song_file" | cksum | cut -d' ' -f1)
    cover="$cache_dir/mpd-cover-$uri_hash.jpg"
    img="$ROFI_DIR/images/flowers-2.png"
    if _cover_valid "$cover"; then
        img="$cover"
    else
        rm -f "$cover"
        fetch_cover "$song_file" "$cover" && img="$cover"
    fi
    MODULE_THEME_STR=(
        "icon-cover { enabled: true; filename: \"$img\"; size: 200; expand: false; margin: 0; border-radius: 20px; background-color: transparent; }"
        "mainbox { enabled: true; padding: 20px; background-color: transparent; orientation: horizontal; children: [\"icon-cover\", \"rightbox\"]; }"
        "rightbox { enabled: true; orientation: vertical; spacing: 20px; margin: 10px; background-color: transparent; children: [\"inputbar\", \"message\", \"listview\"]; }"
        "element { padding: 10px 0px 10px 8px;}"
        "element-text { font: \"JetBrains Mono Nerd Font 18\";}"
        "* { font: \"JetBrains Mono Nerd Font 12\";}"
        "listview {flow: horizontal;}"
    )
fi

play_icon=$([[ "$status" == "playing" ]] && echo "" || echo "")
play_label=$([[ "$status" == "playing" ]] && echo "Pause" || echo "Play")

play_mode=$(_play_mode_from_flags "$repeat_state" "$random_state" "$single_state")
mode_icon=$(_play_mode_icon "$play_mode")
volume_pct=$(_volume_percent "$(mpc status "%volume%")")
volume_icon=$(_volume_level "$volume_pct")

# 歌词入口: 任一歌词窗口开启时高亮 (0-based index 6)
active_idx=""
{ _lyric_on osd || _lyric_on scroll; } && active_idx="6"
MODULE_ACTIVE="$active_idx"
MODULE_URGENT=""

module_parse <<MODULES
play-pause|${play_icon}|${play_label}|
stop||Stop|
prev|󰒮|Previous|
next|󰒭|Next|
play-mode|${mode_icon}|Play Mode|
volume|${volume_icon}|Volume|
lyrics|󰨖|Lyrics|
MODULES

_handle_play_icon() {
    [[ "$status" == "playing" ]] && echo "media-playback-pause-symbolic" || echo "media-playback-start-symbolic"
}

# 有桥时直接返回 (MPRIS 接管通知, 避免重复); 无桥时手动 notify 兜底
_notify_song() { # icon
    _have_mpris && return 0
    notify-send -c mpd -i "$1" \
        -h string:x-dunst-stack-tag:music_info \
        "$(get_current_song)"
}

handle_play_pause() {
    mpc -q toggle
    _notify_song "$(_handle_play_icon)"
}
handle_stop() { mpc -q stop; }
handle_prev() {
    mpc -q prev
    _notify_song "$(_handle_play_icon)"
}
handle_next() {
    mpc -q next
    _notify_song "$(_handle_play_icon)"
}

# 运行中 → 翻转目标 key, 应用自行隐藏/重建对应窗口 (应用留在托盘);
# 未运行 → 先拉起, 等 Daemon 就绪后再开启 (冷启动先写配置会丢, 见 _osd_wait_daemon)。
# 打开时若当前连的不是 mpd (Firefox/WebKit 抢占), 重启到只暴露 mpd 的过滤代理。
_lyric_toggle() { # osd|scroll
    local mode="$1" what
    case "$mode" in
    osd) what="OSD lyrics" ;;
    scroll) what="Desktop lyrics" ;;
    *) return 1 ;;
    esac
    if ! _osd_running; then
        if ! command -v osdlyrics >/dev/null 2>&1; then
            notify-send -c tools -i dialog-error "Lyrics" "osdlyrics not found. Please install osdlyrics"
            return
        fi
        _osd_start_filtered || setsid -f osdlyrics >/dev/null 2>&1
        _osd_wait_daemon && _lyric_set "$mode" true
        return
    fi
    local want=true
    _lyric_on "$mode" && want=false
    if [[ "$want" == true ]] && ! _osd_player_is_mpd; then
        _osd_stop
        _osd_start_filtered || setsid -f osdlyrics >/dev/null 2>&1
        _osd_wait_daemon && _lyric_set "$mode" true
        return
    fi
    _lyric_set "$mode" "$want" || notify-send -c tools -i dialog-error "Lyrics" "Failed to toggle $what"
}

# 兼容旧调用/测试
handle_osd_lyrics() { _lyric_toggle osd; }

handle_lyrics() {
    local osd_state scroll_state choice
    _lyric_on osd && osd_state="on" || osd_state="off"
    _lyric_on scroll && scroll_state="on" || scroll_state="off"
    choice=$(
        printf '󰨖 OSD Lyrics\t%s\n󰯂 Desktop Lyrics\t%s\n' \
            "$osd_state" "$scroll_state" |
            column -t -o '           ' -s $'\t' |
            MODULE_THEME="$SUBMENU_THEME" MODULE_WIDTH="$SUBMENU_WIDTH" \
                module_sub_rofi "Lyrics" "Toggle lyric windows"
    )
    case "$choice" in
    *"OSD Lyrics"*) _lyric_toggle osd ;;
    *"Desktop Lyrics"*) _lyric_toggle scroll ;;
    esac
}

module_loop
