# Icons initial
declare -A icons
icons["cpu"]=""
icons["temp"]=""
icons["memory"]=""
icons["disk"]=""
icons["volume"]=""
icons["volume_off"]=""
icons["volume_mute"]=""
icons["traffic_rx"]=""
icons["traffic_tx"]=""

STACKED_SPLIT="^s^"

print_date() {
    timeIcons=('' '' '' '' '' '' '' '' '' '' '' '')
    local now md wd hour hm rest
    printf -v now '%(%m/%d|%a|%l|%R)T' -1
    md=${now%%|*}
    rest=${now#*|}
    wd=${rest%%|*}
    rest=${rest#*|}
    hour=${rest%%|*}
    hm=${rest#*|}

    if [ -f "$HOME/.local/state/dwm/status/date-collapse" ]; then
        printf '%s (%s)%s %s %s' "$md" "$wd" "$STACKED_SPLIT" "${timeIcons[$((hour % 12))]}" "$hm"
    else
        printf '%s(%s) %s %s' "$md" "$wd" "${timeIcons[$((hour % 12))]}" "$hm"
    fi
}

# 通用进度条: 外框(+可选端子) / 内底 / 按比例填充, 末尾 ^d^ 复位色 + ^fN^ 前移留白
# bar_gauge <x> <y> <w> <h> <pct> <fg> <h|v> <advance> [nub_w] [inner_fg]
#   h: 横向, 从右向左填充 (电池); v: 纵向, 从下向上填充 (VPS 余量)
#   fg 为边框/端子色, inner_fg 为填充色 (缺省同 fg)
#   nub_w 为端子宽度 (电池正极), 缺省无端子
bar_gauge() {
    local x=$1 y=$2 w=$3 h=$4 pct=$5 fg=$6 axis=$7 adv=$8 nub=${9:-0}
    local inner_fg=${10:-$fg}
    local border=1 padding=1

    # 超额/负值钳制, 不把矩形画出框外
    ((pct > 100)) && pct=100
    ((pct < 0)) && pct=0

    # 端子: 右侧, 60% 高, 垂直居中
    if ((nub > 0)); then
        local rh=$((h * 60 / 100))
        printf '^c%s^' "$fg"
        printf '^r%d,%d,%d,%d^' "$x" "$((y + (h - rh) / 2))" "$nub" "$rh"
        x=$((x + nub)) w=$((w - nub))
    fi

    # 外框
    printf '^c%s^' "$fg"
    printf '^r%d,%d,%d,%d^' "$x" "$y" "$w" "$h"

    # 内底
    printf '^c%s^' "$black"
    printf '^r%d,%d,%d,%d^' "$((x + border))" "$((y + border))" \
        "$((w - 2 * border))" "$((h - 2 * border))"

    # 填充只占边框内、padding 内的区域; 非零比例至少留 1px (低电量/低余量仍可见)
    local inner_w=$((w - 2 * border - 2 * padding))
    local inner_h=$((h - 2 * border - 2 * padding))
    if ((pct > 0)); then
        local fill
        printf '^c%s^' "$inner_fg"
        if [[ $axis == h ]]; then
            fill=$((inner_w * pct / 100))
            ((fill < 1)) && fill=1
            printf '^r%d,%d,%d,%d^' "$((x + border + padding + inner_w - fill))" \
                "$((y + border + padding))" "$fill" "$inner_h"
        else
            fill=$((inner_h * pct / 100))
            ((fill < 1)) && fill=1
            printf '^r%d,%d,%d,%d^' "$((x + border + padding))" \
                "$((y + h - border - padding - fill))" "$inner_w" "$fill"
        fi
    fi

    printf '^d^^f%d^' "$adv"
}

print_battery() {
    command -v acpi >/dev/null 2>&1 || {
        system-notify critical "Tool Not Found" "please install acpi"
        return
    }

    local line rest status percent fg
    line=$(acpi -b)
    line=${line%%$'\n'*}
    [[ $line == *": "* ]] || return
    rest=${line#*": "}
    status=${rest%%,*}
    rest=${rest#*", "}
    percent=${rest%%%*}
    [[ $percent =~ ^[0-9]+$ ]] || return

    if [[ "$status" == "Discharging" ]]; then
        ((percent >= 20)) && fg="$white" || fg="$red"
    else
        fg="$green"
    fi

    bar_gauge 8 11 18 10 "$percent" "$white" h 32 2 "$fg"
}

print_volume() {
    command -v amixer >/dev/null 2>&1 || {
        system-notify critical "Tool Not Found" "please install alsa-utils"
        return
    }

    # amixer 走 ALSA default (本机是 pipewire-pulse 插件). 音频服务卡住时单次
    # 调用会阻塞 ~30s, 而 refresh 是串行循环, 一个慢 block 就会冻结整条状态栏.
    local out volume="" status="" fg icon
    out=$(timeout 1 amixer get Master 2>/dev/null)
    while [[ $out =~ \[([0-9]+)%\][[:space:]]+\[(on|off)\] ]]; do
        volume=${BASH_REMATCH[1]}
        status=${BASH_REMATCH[2]}
        out=${out#*"${BASH_REMATCH[0]}"}
    done
    [ -n "$volume" ] || return

    if [ "$status" == "off" ]; then
        fg="$red"
        icon=${icons[volume_mute]}
    elif ((volume == 0)); then
        fg="$yellow"
        icon=${icons[volume_off]}
    else
        fg="$white"
        icon=${icons[volume]}
    fi
    printf "^c$fg^$icon"
    # printf "%s %2d" $icon $volume
}

print_brightness() {
    # 获取第一个 backlight 设备
    local dev
    dev=$(ls /sys/class/backlight | head -n1) || return

    # 读取当前亮度和最大亮度
    local cur max percent
    cur=$(cat /sys/class/backlight/"$dev"/brightness)
    max=$(cat /sys/class/backlight/"$dev"/max_brightness)

    # 计算百分比
    percent=$((100 * cur / max))

    # 输出图标 + 百分比
    local icon="󰃟"
    printf "%s %2d%%" "$icon" "$percent"
}

print_wifi() {
    local wifi=$(iwgetid -r)
    local icon="󰖩"

    [ -z "$wifi" ] && icon="󰖪"

    printf "%s %s" $icon $wifi
}

# Disk free space size
print_disk() {
    local mountpoint=$1 out avail usage fg="$white"

    out=$(df -h "$mountpoint" 2>/dev/null)
    [[ $out =~ $'\n'[^[:space:]]+[[:space:]]+[^[:space:]]+[[:space:]]+[^[:space:]]+[[:space:]]+([^[:space:]]+)[[:space:]]+([0-9]+)% ]] || return
    avail=${BASH_REMATCH[1]}
    usage=${BASH_REMATCH[2]}

    ((usage > 90)) && fg="$yellow"
    printf "^c$fg^${icons[disk]}  $avail"
}

# Memory usage
print_mem() {
    local key val total="" avail="" used usage tenths rem half fg
    while read -r key val _; do
        case "$key" in
        MemTotal:) total=$val ;;
        MemAvailable:) avail=$val ;;
        esac
        [[ -n $total && -n $avail ]] && break
    done </proc/meminfo
    [[ -n $total && -n $avail ]] || return

    used=$((total - avail))
    usage=$((100 * used / total))
    fg="$white"
    ((usage > 90)) && fg="$yellow"

    tenths=$((used * 10 / 1048576))
    rem=$((used * 10 % 1048576))
    half=524288
    if ((rem > half || (rem == half && (tenths & 1)))); then ((tenths++)); fi
    printf "^c$fg^${icons[memory]} %4sG" "$((tenths / 10)).$((tenths % 10))"
}

cpu_temperature_filepath=""

print_temperature() {
    if [ -z "$cpu_temperature_filepath" ]; then
        vendor=$(awk '$1=="vendor_id" {print $3;exit}' /proc/cpuinfo)
        case $vendor in
        "GenuineIntel")
            cpu_temperature_filepath=$(awk '$1=="x86_pkg_temp" {sub("/[^/]+$","",FILENAME); print FILENAME}' /sys/class/thermal/thermal_zone*/type)"/temp"
            ;;
        "AuthenticAMD")
            cpu_temperature_filepath=$(awk '$1=="k10temp" {sub("/[^/]+$","",FILENAME); print FILENAME}' /sys/class/hwmon/hwmon*/name)"/temp1_input"
            ;;
        *)
            system-notify critical "[DWM STATUS BAR] Unsupported Arch" "unsupported arch $vendor to get cpu temperature" && return
            ;;
        esac
    fi

    read temp <"$cpu_temperature_filepath"
    temp=$((temp / 1000))

    fg=$white

    [ $temp -ge 70 ] && fg="$yellow"

    printf "^c$fg^${icons["temp"]} ${temp}°C"
}

print_cpu() {
    local cpu_usage=0

    # daemon 写缓存已改原子替换; 读端再兜一层, 文件缺失/半行/脏值按 0
    [ -r "$cpu_usage_path" ] && read cpu_usage <"$cpu_usage_path"
    [[ $cpu_usage =~ ^[0-9]+$ ]] || cpu_usage=0
    fg=$white

    ((cpu_usage >= 80)) && fg="$yellow"

    # output
    printf "^c$fg^${icons[cpu]} %3d%%" "$cpu_usage"
    [ -f "$HOME/.local/state/dwm/status/cpu-collapse" ] && printf "$STACKED_SPLIT" || true
    print_temperature
}

print_weather() {
    local emoji label temp
    IFS=$'\t' read -r emoji label temp <"$weather_path"
    [ -n "$emoji" ] || return

    if [ -f "$HOME/.local/state/dwm/status/weather-collapse" ]; then
        printf "%s^s^%s" "$emoji $label" "$temp"
    else
        printf "%s %s" "$emoji $label" "$temp"
    fi
}

human_speed() {
    local bytes=${1:-0}

    [[ $bytes =~ ^[0-9]+$ ]] || bytes=0
    if ((bytes < 1024)); then
        printf "%5dB/s" "$bytes"
        return
    fi

    local div unit tenths rem half
    if ((bytes < 1048576)); then
        div=1024 unit=K
    elif ((bytes < 1073741824)); then
        div=1048576 unit=M
    else
        div=1073741824 unit=G
    fi
    tenths=$((bytes * 10 / div))
    rem=$((bytes * 10 % div))
    half=$((div / 2))
    if ((rem > half || (rem == half && (tenths & 1)))); then ((tenths++)); fi
    printf '%5s%s/s' "$((tenths / 10)).$((tenths % 10))" "$unit"
}

# Network traffic
print_speed() {
    # interface_name / interface_type / interface_ipv4 / ifrxspeed / iftxspeed
    local iface iftype ipv4 rx tx

    # 启动时 daemon 可能还没写缓存; 缺文件直接返回, 半行/脏值按 0 处理
    [ -r "$network_traffic_path" ] || return
    read iface iftype ipv4 rx tx <"$network_traffic_path"
    [[ $rx =~ ^[0-9]+$ ]] || rx=0
    [[ $tx =~ ^[0-9]+$ ]] || tx=0

    local tx_fg="$white" rx_fg="$white"
    ((tx >= 2097152)) && tx_fg="$yellow" # 2MiB/s 上行
    ((rx >= 5242880)) && rx_fg="$yellow" # 5MiB/s 下行

    printf "^c$tx_fg^"
    ((tx > 0)) && printf "${icons[traffic_tx]} " || printf "  "
    human_speed $tx
    [ -f "$HOME/.local/state/dwm/status/net-traffic-collapse" ] && printf "$STACKED_SPLIT" || printf " "
    printf "^c$rx_fg^"
    ((rx > 0)) && printf "${icons[traffic_rx]} " || printf "  "
    human_speed $rx
}

# VPS 流量额度: 只读 daemon 写好的缓存, 绝不联网
print_vps_bandwidth() {
    [ -f "$vpsbandwidth_cache" ] || return

    local used limit percent _ts stale
    IFS='|' read -r used limit percent _ts stale <"$vpsbandwidth_cache" 2>/dev/null
    [[ -n $used && -n $limit && -n $percent ]] || return

    # 10# 防 "08" 被算术当八进制
    local used_g=$((10#${used%.*})) limit_g=$((10#${limit%.*})) pct=$((10#${percent%.*}))

    local x=0 y=4 w=10 h=24 f=20
    if [ ! -f "$HOME/.local/state/dwm/status/vpsbandwidth-collapse" ]; then
        local width=${#limit_g}
        printf "^c$white^usage:%${width}dG${STACKED_SPLIT}limit:%${width}dG" "$used_g" "$limit_g"
        [[ $stale == 1 ]] && printf "!"
    else
        x=4
    fi

    local fg="$green"
    if ((pct >= 90)); then
        fg="$red"
    elif ((pct >= 80)); then
        fg="$yellow"
    fi

    # 右侧 10x24 竖条: 余量 (100 - 已用%), 从下向上填充; 耗尽/超额时 bar_gauge 钳制为空
    bar_gauge $x $y $w $h "$pct" "$white" v $f 0 "$fg"
}
