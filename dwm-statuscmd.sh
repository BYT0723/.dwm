#!/bin/bash

#
#  Handle the statusBar click event
#  see file config.h variable statuscmds
#
#

ROFI_SCRIPT_DIR="$(dirname $0)/rofi/scripts"
TOOLS_DIR="$(dirname $0)/tools"
WORK_DIR=$(dirname $0)
terminal="${TERMINAL:-st}"

_topen() {
    case "$terminal" in
    kitty) "$terminal" "$@" ;;
    *) "$terminal" -e "$@" ;;
    esac
}
_ftopen() {
    local w=120 h=36
    case "$terminal" in
    kitty) "$terminal" --class float-term -o font_size=10 -o initial_window_width=${w}c -o initial_window_height=${h}c "$@" ;;
    st) "$terminal" -c float-term -g ${w}x${h} -s 14 -e "$@" ;;
    *) "$terminal" --class float-term -e "$@" ;;
    esac
}

source "$WORK_DIR/utils/notify.sh"
source "$WORK_DIR/utils/vpsbandwidth.sh"
source "$WORK_DIR/status-ids.sh" # ST_* block ids, derived from status-ids.def

# --- Command functions (only for actions that need flow control / return) ---

_battery_dpms() {
    local timeout=$(xset q | grep "timeout" | awk '{print $2}')
    local dpms=$(xset q | grep "DPMS" | tail -n 1 | awk '{print $3}')
    notify-send -c status -i display "DPMS" -h string:x-dunst-stack-tag:dpms "\
ScreenSaver: $([ "$timeout" -gt 0 ] && echo "Enabled" || echo "Disabled")\n\
DPMS:        $dpms"
}

_cpu_monitor() {
    command -v htop >/dev/null 2>&1 && {
        _topen htop
        return
    }
    command -v btop >/dev/null 2>&1 && {
        _topen btop
        return
    }
    command -v top >/dev/null 2>&1 && {
        _topen top
        return
    }
    system-notify normal "Tool Not Found" "please install one of btop,htop,top"
}

_net_speedtest() {
    command -v speedtest >/dev/null 2>&1 && {
        _topen speedtest
        return
    }
    system-notify normal "Tool Not Found" "please install speedtest-cli"
}

_mpd_rmpc() {
    command -v rmpc >/dev/null 2>&1 && {
        _ftopen rmpc
        return
    }
    system-notify normal "Tool Not Found" "please install rmpc"
}

_mpd_volume() {
    case "$1" in
    up)
        mpc volume +2
        ;;
    down)
        mpc volume -2
        ;;
    *)
        return
        ;;
    esac
    volume=$(mpc volume | grep -oP '\d+(?=%)')
    notify-send -c tools -h string:x-dunst-stack-tag:mpd-volume -h int:value:"$volume" "  $volume"
}

_volume_ncpamixer() {
    command -v ncpamixer >/dev/null 2>&1 && {
        _ftopen ncpamixer
        return
    }
    system-notify normal "Tool Not Found" "please install ncpamixer"
}

_mail_aerc() {
    if command -v aerc >/dev/null 2>&1; then
        _topen aerc
        [ -z "$(pgrep -f "bash $TOOLS_DIR/mail.sh")" ] && bash "$TOOLS_DIR/mail.sh" &
        return
    fi
    system-notify normal "Tool Not Found" "please install aerc"
}

_rss_notify() {
    command -v newsboat >/dev/null 2>&1 && {
        notify-send -c history-ignore -i rss "$(newsboat -x print-unread)"
        return
    }
    system-notify normal "Tool Not Found" "please install newsboat"
}

_rss_launch() {
    command -v newsboat >/dev/null 2>&1 && {
        _topen newsboat
        return
    }
    system-notify normal "Tool Not Found" "please install newsboat"
}

_docker_list() {
    local d="/tmp/dwm-status" out=""
    [ -f "$d/docker-list" ] && out=$(awk -F'|' '{print $3" ("$2")"}' "$d/docker-list")
    [ -f "$d/docker-disk" ] && out+=$'\n\n'"$(cat "$d/docker-disk")"
    notify-send -c status -i docker -h string:x-dunst-stack-tag:dockerStatus "Docker" "${out:-no data (daemon down?)}"
}

_proxy_fmt_bytes() {
    awk -v n="${1:-0}" 'BEGIN {
        split("B KiB MiB GiB TiB", u, " ")
        i = 1
        while (n >= 1024 && i < 5) { n /= 1024; i++ }
        if (i == 1) printf "%d %s", n, u[i]
        else printf "%.1f %s", n, u[i]
    }'
}

_proxy_fmt_uptime() {
    local s=${1:-0} d h m
    [[ $s =~ ^[0-9]+$ ]] || s=0
    d=$((s / 86400)) h=$(((s % 86400) / 3600)) m=$(((s % 3600) / 60))
    if ((d > 0)); then
        printf '%dd %dh' "$d" "$h"
    elif ((h > 0)); then
        printf '%dh %dm' "$h" "$m"
    else
        printf '%dm' "$m"
    fi
}

_proxy_notify() { # title message
    notify-send -c status -i network-wired -h string:x-dunst-stack-tag:proxyStatus "$1" "$2"
}

_dae_runtime_status() {
    local api=${DAE_API:-http://127.0.0.1:9527} secret=${DAE_API_SECRET:-}
    local -a args=(-s -m 2 -H "Accept: application/json")
    [[ -n "$secret" ]] && args+=(-H "Authorization: Bearer $secret")
    api=${api%/}

    local body
    body=$(curl "${args[@]}" "$api/api/v1/runtime" 2>/dev/null) || {
        _proxy_notify "dae Runtime" "API unreachable: $api"
        return
    }
    if ! jq -e '.lifecycle' >/dev/null 2>&1 <<<"$body"; then
        local err
        err=$(jq -r '.error.message // empty' <<<"$body" 2>/dev/null)
        _proxy_notify "dae Runtime" "${err:-invalid response from $api}"
        return
    fi

    local state uptime total tcp udp uprate downrate upbytes downbytes cpu cpu_str msg
    read -r state uptime total tcp udp uprate downrate upbytes downbytes cpu < <(
        jq -r '[.lifecycle.state // "?", .lifecycle.uptime_seconds // "0",
            .traffic.connections.total // 0, .traffic.connections.tcp // 0,
            .traffic.connections.udp // 0,
            .traffic.rates.upload_bytes_per_second // "0",
            .traffic.rates.download_bytes_per_second // "0",
            .traffic.bytes.upload // "0", .traffic.bytes.download // "0",
            .process.cpu_percent // 0] | @tsv' <<<"$body"
    )
    cpu_str=$(awk -v c="$cpu" 'BEGIN {
        if (c == int(c)) printf "%d", c
        else printf "%.1f", c
    }')

    msg=$(printf 'state: %s\nuptime: %s\nconnections: %s (tcp %s / udp %s)\nrate: ↑ %s/s  ↓ %s/s\ntotal: ↑ %s  ↓ %s\ncpu: %s%%' \
        "$state" "$(_proxy_fmt_uptime "$uptime")" "$total" "$tcp" "$udp" \
        "$(_proxy_fmt_bytes "$uprate")" "$(_proxy_fmt_bytes "$downrate")" \
        "$(_proxy_fmt_bytes "$upbytes")" "$(_proxy_fmt_bytes "$downbytes")" "$cpu_str")
    _proxy_notify "dae Runtime" "$msg"
}

_proxy_daemon() { # 在跑的代理 → dae / sing-box / 空 (dae 优先, 同 module.sh)
    if pgrep -x dae >/dev/null; then
        printf 'dae\n'
    elif pgrep -x sing-box >/dev/null; then
        printf 'sing-box\n'
    fi
}

_proxy_left_click() {
    case "$(_proxy_daemon)" in
    dae) "$ROFI_SCRIPT_DIR/dae.sh" ;;
    sing-box) "$ROFI_SCRIPT_DIR/sing-box.sh" ;;
    *) _proxy_notify "Proxy" "dae / sing-box not running" ;;
    esac
}

_proxy_right_click() {
    case "$(_proxy_daemon)" in
    dae) _dae_runtime_status ;;
    sing-box) xdg-open "http://127.0.0.1:9090/ui" ;;
    *) _proxy_notify "Proxy" "dae / sing-box not running" ;;
    esac
}

_docker_monitor() {
    command -v lazydocker >/dev/null 2>&1 && {
        _topen lazydocker
        return
    }
    system-notify normal "Tool Not Found" "please install lazydocker"
}

_vpsbandwidth_notify() {
    if [[ ! -f $vpsbandwidth_cache ]]; then
        info-notify normal "VPS Bandwidth" "no data yet (status daemon starting?)"
        return
    fi

    local used limit percent ts stale free when msg
    IFS='|' read -r used limit percent ts stale <"$vpsbandwidth_cache"
    free=$(awk -v l="$limit" -v u="$used" 'BEGIN { printf "%.1f", l - u }')
    when=$(date -d "@${ts:-0}" '+%F %R' 2>/dev/null) || when="?"

    msg=$(printf 'Used:    %s / %s GB (%s%%)\nFree:    %s GB\nUpdated: %s' \
        "$used" "$limit" "$percent" "$free" "$when")
    [[ $stale == 1 ]] && msg+=$'\n! last refresh failed'

    notify-send -c status -i network-server -h string:x-dunst-stack-tag:vpsbandwidth \
        "VPS Bandwidth" "$msg"
}

# --- Dispatch table ---
# key = [cmdIndex,clickType]; cmdIndex is $ST_* from status-ids.def, the same
# id dwm reports as $INDEX. Never hardcode the number here.
# value = function name (for multi-line) or inline command string (for one-liners)

left=1 middle=2 right=3 scroll_up=4 scroll_down=5

declare -A actions=(
    [$ST_DATE,$left]='"$WORK_DIR/tools/calendar.sh" lunar'
    [$ST_DATE,$right]='D="$HOME/.local/state/dwm/status"; [[ -f "$D/date-collapse" ]] && rm -f "$D/date-collapse" || { mkdir -p "$D" && touch "$D/date-collapse"; }'
    [$ST_BATTERY,$left]='notify-send -c status -i battery -h string:x-dunst-stack-tag:batteryInformation "Battery" "$(acpi -i)"'
    [$ST_BATTERY,$right]=_battery_dpms
    [$ST_BATTERY,$scroll_up]='"$TOOLS_DIR/brightness.sh" up'
    [$ST_BATTERY,$scroll_down]='"$TOOLS_DIR/brightness.sh" down'
    [$ST_VOLUME,$left]='"$TOOLS_DIR/volume.sh" toggle'
    [$ST_VOLUME,$right]=_volume_ncpamixer
    [$ST_VOLUME,$scroll_up]='"$TOOLS_DIR/volume.sh" up'
    [$ST_VOLUME,$scroll_down]='"$TOOLS_DIR/volume.sh" down'
    [$ST_DISK,$left]='notify-send -c status -h string:x-dunst-stack-tag:diskInformation "💾 Storage" "$(LANG=en_US.UTF-8 df -h -x tmpfs -x devtmpfs)"'
    [$ST_CPU,$left]=_cpu_monitor
    [$ST_CPU,$right]='D="$HOME/.local/state/dwm/status"; [[ -f "$D/cpu-collapse" ]] && rm -f "$D/cpu-collapse" || { mkdir -p "$D" && touch "$D/cpu-collapse"; }'
    [$ST_WEATHER,$left]='W="$HOME/.local/state/dwm/cache"; notify-send -c status -i weather -h string:x-dunst-stack-tag:weatherForecast "Weather Forecast" "当前天气:$(tr "\t" " " < "$W/weather")\n\n$(cat "$W/weather-forecast")"'
    [$ST_WEATHER,$middle]='xdg-open https://wttr.in/?T'
    [$ST_WEATHER,$right]='D="$HOME/.local/state/dwm/status"; [[ -f "$D/weather-collapse" ]] && rm -f "$D/weather-collapse" || { mkdir -p "$D" && touch "$D/weather-collapse"; }'
    [$ST_MPD,$left]='"$ROFI_SCRIPT_DIR/mpd.sh"'
    [$ST_MPD,$middle]='systemctl --user stop mpdris2-rs.service mpd.service'
    [$ST_MPD,$scroll_up]='_mpd_volume up'
    [$ST_MPD,$scroll_down]='_mpd_volume down'
    [$ST_MPD,$right]=_mpd_rmpc
    [$ST_NET,$middle]=_net_speedtest
    [$ST_NET,$right]='D="$HOME/.local/state/dwm/status"; [[ -f "$D/net-traffic-collapse" ]] && rm -f "$D/net-traffic-collapse" || { mkdir -p "$D" && touch "$D/net-traffic-collapse"; }'
    [$ST_MAIL,$left]='thunderbird -mail &'
    [$ST_MAIL,$right]=_mail_aerc
    [$ST_RSS,$left]=_rss_notify
    [$ST_RSS,$right]=_rss_launch
    [$ST_PROXY,$left]=_proxy_left_click
    [$ST_PROXY,$right]=_proxy_right_click
    [$ST_NOTIFY,$left]='(n=$(dunstctl count history); while ((n-- > 0)); do dunstctl history-pop; done)'
    [$ST_NOTIFY,$right]='"$ROFI_SCRIPT_DIR/notification.sh"'
    [$ST_SCREENCAST,$left]='"$ROFI_SCRIPT_DIR/screencast.sh"'
    [$ST_SCREENCAST,$right]='"$TOOLS_DIR/screencast.sh" stop'
    [$ST_DOCKER,$left]=_docker_list
    [$ST_DOCKER,$right]=_docker_monitor
    [$ST_VPSBANDWIDTH,$left]=_vpsbandwidth_notify
    [$ST_VPSBANDWIDTH,$middle]=vpsbandwidth_open_page
    [$ST_VPSBANDWIDTH,$right]='D="$HOME/.local/state/dwm/status"; [[ -f "$D/vpsbandwidth-collapse" ]] && rm -f "$D/vpsbandwidth-collapse" || { mkdir -p "$D" && touch "$D/vpsbandwidth-collapse"; }'
)

# --- Main dispatch ---

cmdIndex=$1
shift
buttonType=${1:-0}

action=${actions[$cmdIndex,$buttonType]}
if [[ -n ${action:-} ]]; then
    if declare -f "$action" >/dev/null 2>&1; then
        "$action" >>~/.statuscmd.log
    else
        eval "$action"
    fi
fi
