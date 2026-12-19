#!/bin/bash

WORK_DIR=$(dirname "${BASH_SOURCE[0]}")
source "$WORK_DIR/utils/weather.sh"
source "$WORK_DIR/utils/notify.sh"
source "$WORK_DIR/utils/vpsbandwidth.sh"

# colorscheme
black=#1e222a
yellow=#ffff00
green=#7eca9c
white=#abb2bf
blue=#7aa2f7
cyan=#7dcfff
red=#d47d85

# load color from xrdb (.Xresources)
eval "$(
    xrdb -query | awk -F: '
    {
      gsub(/^[ \t]+/, "", $2)
      map[$1]=$2
    }

    END {
      theme = map["dwm.col_theme"]

      for (k in map) {
        if (k !~ /^dwm\.col_/) continue

        name = k
        sub(/^dwm\.col_/, "", name)

        # theme logic
        if (theme == "light") {
          # light: prefer light_ if exists, fallback normal
          if (name ~ /^light_/) {
            base = name
            sub(/^light_/, "", base)

            # ensure fallback exists
            if (map[k] != "") {
              printf("%s=%s\n", base, map[k])
            }
          }
        } else {
          # dark: normal colors only
          if (name !~ /^light_/) {
            printf("%s=%s\n", name, map[k])
          }
        }
      }
    }'
)"

cache_dir="/tmp/dwm-status"
mkdir -p "$cache_dir"

cpu_usage_path="$cache_dir/cpu_usage"
weather_path="$HOME/.local/state/dwm/cache/weather"
weather_forecast_path="$HOME/.local/state/dwm/cache/weather-forecast"
network_traffic_path="$cache_dir/network-traffic-rx"
mail_unread_path="$cache_dir/mail-unread"
rss_unread_path="$cache_dir/rss-unread"
mpd_status_path="$cache_dir/mpd-status"
docker_count_path="$cache_dir/docker-count"
docker_list_path="$cache_dir/docker-list"
docker_disk_path="$cache_dir/docker-disk"
proxy_state_path="$cache_dir/proxy-state"

mail_account_config=$HOME/.config/dwm/mail.json

source "$(dirname "${BASH_SOURCE[0]}")/dwm-status-print.sh"
update_cpu_daemon() {
    local interval=${1:-2}

    # 保存上一次采样
    local prev_total=0
    local prev_idle=0

    while true; do
        # 读取第一行 cpu 汇总
        read -r _ user nice system idle iowait irq softirq steal _ </proc/stat

        # idle 时间
        local idle_time=$((idle + iowait))

        # 总时间
        local total_time=$((user + nice + system + idle + iowait + irq + softirq + steal))

        # 第一次调用只初始化
        if ((prev_total == 0)); then
            prev_total=$total_time
            prev_idle=$idle_time
            printf '0\n' >"$cpu_usage_path.tmp" &&
                mv -f "$cpu_usage_path.tmp" "$cpu_usage_path"

            sleep $interval
            continue
        fi

        # 差值
        local delta_total=$((total_time - prev_total))
        local delta_idle=$((idle_time - prev_idle))

        # 保存
        prev_total=$total_time
        prev_idle=$idle_time

        ((delta_total == 0)) && sleep $interval && continue

        # 计算使用率
        local usage=$(((100 * (delta_total - delta_idle)) / delta_total))

        printf '%s\n' "$usage" >"$cpu_usage_path.tmp" &&
            mv -f "$cpu_usage_path.tmp" "$cpu_usage_path"

        sleep $interval
    done
}

update_traffic_daemon() {
    local interval=${1:-1}
    local iface route_if route_dest route_rest last_iface iftype ipv4 prev_rx prev_tx now_rx now_tx

    while true; do
        iface=""
        while read -r route_if route_dest route_rest; do
            if [[ $route_dest == 00000000 ]]; then
                iface=$route_if
                break
            fi
        done </proc/net/route

        if [[ -z $iface || ! -e /sys/class/net/$iface/statistics/rx_bytes ]]; then
            sleep "$interval"
            continue
        fi

        # 接口变化重置
        if [[ "$iface" != "$last_iface" ]]; then
            read prev_rx </sys/class/net/$iface/statistics/rx_bytes
            read prev_tx </sys/class/net/$iface/statistics/tx_bytes
            last_iface=$iface
            ipv4=$(ip -4 addr show $iface | awk '/inet / {print $2}' | cut -d/ -f1)
            [ -d "/sys/class/net/$iface/wireless" ] && iftype="wireless" || iftype="ethernet"
            sleep "$interval"
            continue
        fi

        [ -z "$prev_rx" ] && read prev_rx </sys/class/net/$iface/statistics/rx_bytes
        [ -z "$prev_tx" ] && read prev_tx </sys/class/net/$iface/statistics/tx_bytes

        sleep "$interval"

        read now_rx </sys/class/net/$iface/statistics/rx_bytes
        read now_tx </sys/class/net/$iface/statistics/tx_bytes

        printf '%s\n' "$iface $iftype $ipv4 $((now_rx >= prev_rx ? (now_rx - prev_rx) / interval : 0)) $((now_tx >= prev_tx ? (now_tx - prev_tx) / interval : 0))" >"$network_traffic_path.tmp" &&
            mv -f "$network_traffic_path.tmp" "$network_traffic_path"

        prev_rx=$now_rx
        prev_tx=$now_tx
    done
}

update_mpd_daemon() {
    local retry_interval=${1:-1}
    while true; do
        # 尝试获取 MPD 状态，如果失败就说明 MPD 不可用
        if mpc status >/dev/null 2>&1; then
            [ ! -f "$mpd_status_path" ] && touch $mpd_status_path
            # 事件驱动循环
            mpc idleloop player | while read -r event; do
                state=$(mpc status '%state%')
                name=$(mpc current -f "%title% - %artist%")
                printf "%s|%s" "$name" "$state" >"$mpd_status_path"
            done

            rm -f $mpd_status_path
        else
            # 远程 MPD 没连接上，等待再试
            sleep $retry_interval
        fi
    done
}

# 用于长间隔更新
#
# 上次执行时间落盘 ($DWM_STATUS_INTERVAL_DIR/interval-<task>.last, 默认
# /tmp/dwm-status): 热重启 (dwm SIGHUP → autostart → dwm-status.sh reboot)
# 会重建本 daemon, 只存内存的话每次重启都会立刻再跑一次; VPS 流量/天气都是
# 外部接口, 频繁热重启会变成固定多发请求, 触发限流甚至封控。落盘后同一
# interval 内重启直接跳过 (冷启动 /tmp 已清空或状态损坏时仍然立即执行)。
interval_update_daemon() {
    local interval=600
    local check_interval=60
    local max_time=30

    while getopts "i:c:m:" opt; do
        case $opt in
        i) interval=$OPTARG ;;
        c) check_interval=$OPTARG ;;
        m) max_time=$OPTARG ;;
        esac
    done

    shift $((OPTIND - 1))

    local state_dir=${DWM_STATUS_INTERVAL_DIR:-/tmp/dwm-status}
    local stamp=$state_dir/interval-${*//[^a-zA-Z0-9]/_}.last
    local last_run now

    # 状态损坏/长度异常一律按 0 处理 (fail-open, 别把任务永久锁死)
    last_run=$(cat "$stamp" 2>/dev/null)
    [[ $last_run =~ ^[0-9]{1,11}$ ]] || last_run=0
    last_run=$((10#$last_run))
    mkdir -p "$state_dir" 2>/dev/null

    ((check_interval > interval)) && check_interval=$interval

    while true; do
        now=$(date +%s)
        # 时间戳在未来 (时钟回退): 按未执行处理, 避免任务被永久锁死
        ((last_run > now)) && last_run=0

        if ((now - last_run >= interval)); then
            last_run=$now
            printf '%s\n' "$now" >"$stamp" 2>/dev/null

            if declare -F "$1" >/dev/null; then
                # 是函数 → 当前 shell 执行
                if ! "$@"; then
                    system-notify critical "[DWM Status Interval Update Daemon]" "task timeout or failed: $*"
                fi
            else
                # 是命令 → 用 timeout
                if ! timeout "$max_time" "$@"; then
                    system-notify critical "[DWM Status Interval Update Daemon]" "task timeout or failed: $*"
                fi
            fi
        fi

        sleep "$check_interval"
    done
}

update_weather() {
    local weather=$(ipinfo-openMeteo)
    [ -n "$weather" ] && { mkdir -p "$(dirname "$weather_path")" && echo "$weather" >"$weather_path"; } || true
}

update_weather_forecast() {
    alert=$(weather-forecast 12 "$weather_forecast_path")
    [ -n "$alert" ] && notify-send -c history-ignore -u normal -t 30000 -i weather -h string:x-dunst-stack-tag:weatherAlert "Weather" "$alert" || true
}

# 通过imap更新未读邮件数量
# 不支持163邮箱，因为伞兵网易做了不信任客户端校验
update_mail() {
    local count=0
    local tmpfile
    tmpfile=$(mktemp) || return

    jq -r '.[] | select(.disabled!=true) | "machine \(.server) login \(.user) password \(.pass)"' "$mail_account_config" >"$tmpfile"

    while read -r server; do
        ws=$(curl -s --netrc-file "$tmpfile" "imaps://$server/INBOX;MAILINDEX=1" -X 'SEARCH UNSEEN' | wc -w)
        ((ws > 2)) && ((count += ws - 2))
    done < <(jq -r '.[] | select(.disabled!=true) | .server' "$mail_account_config")

    rm -f "$tmpfile"
    printf '%s\n' "$count" >"$mail_unread_path.tmp" &&
        mv -f "$mail_unread_path.tmp" "$mail_unread_path"
}

update_rss() {
    [ -z "$(command -v newsboat)" ] && system-notify critical "Tool Not Found" "please install newsboat" && return

    newsboat -x print-unread 2>/dev/null | awk '{print $1}' >"$rss_unread_path.tmp" &&
        mv -f "$rss_unread_path.tmp" "$rss_unread_path"
}

# docker 容器状态：stdin 为 `docker ps -a --format '{{.State}}|{{.Status}}|{{.Names}}'`
# 输出 "running total unhealthy restarting"（纯函数，便于单测）
docker_summarize() {
    awk -F'|' '
        { total++ }
        $1=="running" { running++ }
        $2 ~ /\(unhealthy\)/ { unhealthy++ }
        $1=="restarting" { restarting++ }
        END { printf "%d %d %d %d", running+0, total+0, unhealthy+0, restarting+0 }
    '
}

# 快轮询容器列表（默认 5s），慢轮询磁盘占用（默认 300s）
# docker-count: "running total unhealthy restarting"
# docker-list: "state|status|names" 明细，供点击查看
# docker-disk: `docker system df` 明细，供点击查看
update_docker_daemon() {
    local interval=${1:-5} slow=${2:-300}
    local slow_n=$((slow / interval))
    ((slow_n < 1)) && slow_n=1
    local n=0
    while true; do
        if command -v docker >/dev/null 2>&1 && pgrep docker >/dev/null 2>&1; then
            if docker ps -a --format '{{.State}}|{{.Status}}|{{.Names}}' >"$docker_list_path.tmp" 2>/dev/null; then
                mv -f "$docker_list_path.tmp" "$docker_list_path"
                docker_summarize <"$docker_list_path" >"$docker_count_path"
            fi
            if ((n % slow_n == 0)); then
                docker system df --format '{{.Type}} {{.TotalCount}} {{.Size}} {{.Reclaimable}}' >"$docker_disk_path.tmp" 2>/dev/null \
                    && mv -f "$docker_disk_path.tmp" "$docker_disk_path"
            fi
        else
            rm -f "$docker_count_path" "$docker_list_path" "$docker_disk_path"
        fi
        ((n++))
        sleep "$interval"
    done
}

# 代理运行态: dae 支持 suspend (进程在但不代理), sing-box 只有进程存续。
# dae 状态源为 native API lifecycle.state; 5s 轮询写 proxy-state (key=value),
# panes() 只读缓存, 不做网络请求。API 不可达但进程存在时写 unknown (旧图标行为)。
update_proxy_status_daemon() {
    local interval=${1:-5}
    local api=${DAE_API:-http://127.0.0.1:9527}
    local secret=${DAE_API_SECRET:-}
    local state tmp="$proxy_state_path.tmp"
    local -a args=(-s -m 2 -H "Accept: application/json")
    [[ -n "$secret" ]] && args+=(-H "Authorization: Bearer $secret")
    api=${api%/}

    while true; do
        : >"$tmp" 2>/dev/null
        if pgrep -x dae >/dev/null 2>&1; then
            state=$(curl "${args[@]}" "$api/api/v1/runtime" 2>/dev/null |
                jq -r '.lifecycle.state // empty' 2>/dev/null)
            case "$state" in
            running | suspended) ;;
            *) state=unknown ;;
            esac
            printf 'dae=%s\n' "$state" >>"$tmp"
        fi
        pgrep -x sing-box >/dev/null 2>&1 && printf 'sing-box=running\n' >>"$tmp"
        mv -f "$tmp" "$proxy_state_path" 2>/dev/null
        sleep "$interval"
    done
}
