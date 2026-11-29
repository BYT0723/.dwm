#!/usr/bin/env bash
# 状态托盘: 把状态栏里的纯指示器搬到 XEMBED systray (dwm 的 tray)。
#
# 每个指示器一个常驻 `yad --notification --listen` 子进程, 状态变化时通过
# FIFO 推送 icon/tooltip/menu/visible。常驻 + visible: 切显隐 (而不是 spawn/kill)
# 是为了让托盘顺序稳定: dwm 按 class 排名插入, 同 rank 内按出现顺序, 杀掉重生
# 会跳到最后。未激活时 visible:false, dwm 会收回托盘宽度。
#
# 交互: 左键 = dwm-statuscmd.sh <id> 1, 右键菜单项 = ... 3 (mpd 另有 2/4/5),
# 完全复用 dwm-statuscmd.sh 的命令表, 这里不复制任何命令。GtkStatusIcon 没有
# 滚轮信号, 所以 mpd 的音量 ± 并入右键菜单。
#
# 已知约束 (都踩过):
#   - yad 中间键默认 quit → 必须 --no-middle;
#   - FIFO 写端关闭 → yad 收 EOF 退出; 无读端的 printf >fifo 会阻塞 → 用
#     `exec {fd}<>fifo` 常开写端, 每条消息只写 fd;
#   - yad 会留一个 10x10 顶层窗口, dwm 不纳入 client list, 无可见副作用;
#   - yad 的 icon: 只在 visible && embedded 时生效 (行间会跑一次事件循环),
#     显示后的下一个 tick 必须补推一次, 否则停在 yad 应用图标 (绿色爪印);
#   - 图标颜色取自 xrdb 的 theme 调色板, 切主题要重启本进程 (theme.sh 负责)。
#
# 测试缝: DWM_TRAY_NO_DAEMON=1 source 时不进 main, 只定义函数。

set -u

WORK_DIR=$(dirname "$(realpath "${BASH_SOURCE[0]}")")
source "$WORK_DIR/status-ids.sh"
source "$WORK_DIR/dwm-status-tools.sh" # 颜色 (xrdb light/dark) + 缓存路径
source "$WORK_DIR/tools/tray-icon.sh"

TRAY_FIFO_DIR=${TRAY_FIFO_DIR:-/tmp/dwm-status/tray}
TRAY_LOCK=${TRAY_LOCK:-/tmp/dwm-status/tray.lock}
TRAY_INTERVAL=${TRAY_INTERVAL:-1}
TRAY_YAD=${TRAY_YAD:-yad}
screencast_pid_path=${screencast_pid_path:-/tmp/screencaster_pid}

# 托盘 key 列表; 每个 key 一个独立 WM_CLASS `dwm-tray-<key>`, 显示顺序由
# dwm config.h 的 tray_order 逐项决定 (class 名即 yad 的 --name/--class)
TRAY_KEYS=(mail rss notify proxy screencast mpd docker)
declare -A TRAY_GLYPH=(
    [mail]="󰇮"
    [rss]=""
    [notify]=""
    [proxy]="󰖟"
    [screencast]=""
    [mpd]=""
    [docker]=""
)

# 每个图标可能用到的语义色; main 启动时先全部渲染好再 spawn yad, 避免运行中
# 新增图标触发 icon-theme 缓存刷新, 让正在 dock 的 yad 拿到 image-missing
declare -A TRAY_COLORS=(
    [mail]="$yellow"
    [rss]="$yellow"
    [notify]="$yellow"
    [proxy]="$white $yellow"
    [screencast]="$red"
    [mpd]="$white $blue"
    [docker]="$white $blue $yellow $red"
)

# 左键动作 = dwm-statuscmd.sh <ST_ID> 1; 用启动参数 --command 而不是运行时
# action: 启动属性不受 "隐藏时丢弃 icon/action" 的批次规则影响, 也不会因为
# 第一轮推送被吞而永久失效 (首版漏了这一处, 左键点了没反应)
declare -A TRAY_ST=(
    [mail]="$ST_MAIL"
    [rss]="$ST_RSS"
    [notify]="$ST_NOTIFY"
    [proxy]="$ST_PROXY"
    [screencast]="$ST_SCREENCAST"
    [mpd]="$ST_MPD"
    [docker]="$ST_DOCKER"
)

declare -A TRAY_PID=() TRAY_FD=() TRAY_LAST=() TRAY_ICON_RETRY=()

_tray_cmd="$WORK_DIR/dwm-statuscmd.sh"

# yad tooltip 走 Pango markup, 曲名里的 & < > 必须转义
_tray_esc() {
    local s=$1
    s=${s//&/&amp;}
    s=${s//</&lt;}
    s=${s//>/&gt;}
    _tray_text=$s
}

# ---- 状态回调: 只填 _tv (visible 0/1) / _tc (颜色) / _tt (tooltip) / _tm (菜单) ----

tray_state_mail() {
    local unread=0
    [ -r "$mail_unread_path" ] && read -r unread <"$mail_unread_path"
    [[ $unread =~ ^[0-9]+$ ]] || unread=0
    _tv=0 _tc=$yellow _tt="Mail: no unread"
    ((unread > 0)) && _tv=1 _tt="Mail: $unread unread"
    _tm="Open Thunderbird!\"$_tray_cmd\" $ST_MAIL 1|Aerc!\"$_tray_cmd\" $ST_MAIL 3"
}

tray_state_rss() {
    local unread=0
    [ -r "$rss_unread_path" ] && read -r unread <"$rss_unread_path"
    [[ $unread =~ ^[0-9]+$ ]] || unread=0
    _tv=0 _tc=$yellow _tt="RSS: no unread"
    ((unread > 0)) && _tv=1 _tt="RSS: $unread unread"
    _tm="Notify!\"$_tray_cmd\" $ST_RSS 1|Reader!\"$_tray_cmd\" $ST_RSS 3"
}

tray_state_notify() {
    local unread
    _tv=0 _tc=$yellow _tt="Notifications: 0"
    _tm="Pop all!\"$_tray_cmd\" $ST_NOTIFY 1|Notification center!\"$_tray_cmd\" $ST_NOTIFY 3"

    # dunstctl 走 D-Bus, dunst 卡住会一直等; 限时并校验输出 (同 bar 版)
    unread=$(timeout 1 dunstctl count history 2>/dev/null)
    [[ $unread =~ ^[0-9]+$ ]] || return 0
    _tt="Notifications: $unread"
    ((unread > 0)) && _tv=1
}

tray_state_proxy() {
    local dae="" singbox="" key value
    _tv=0 _tc=$white _tt="proxy: not running"
    _tm="Proxy menu!\"$_tray_cmd\" $ST_PROXY 1|Runtime status!\"$_tray_cmd\" $ST_PROXY 3"

    if [ -f "$proxy_state_path" ]; then
        while IFS='=' read -r key value; do
            case "$key" in
            dae) dae=$value ;;
            sing-box) singbox=$value ;;
            esac
        done <"$proxy_state_path"

        if [[ $dae == suspended ]]; then
            _tv=1 _tc=$yellow _tt="dae: suspended"
        elif [[ $dae == running || $dae == unknown ]]; then
            _tv=1 _tc=$white _tt="dae: ${dae:-unknown}"
        elif [[ $singbox == running ]]; then
            _tv=1 _tc=$white _tt="sing-box: running"
        fi
        return 0
    fi

    # 缓存尚未建立 (daemon 未起) → 保留旧的进程探测行为
    if pgrep -x sing-box >/dev/null || pgrep -x dae >/dev/null; then
        _tv=1 _tt="proxy: running"
    fi
}

tray_state_screencast() {
    local pid=""
    _tv=0 _tc=$red _tt="Recording"
    _tm="Screencast menu!\"$_tray_cmd\" $ST_SCREENCAST 1|Stop recording!\"$_tray_cmd\" $ST_SCREENCAST 3"

    [ -r "$screencast_pid_path" ] && read -r pid <"$screencast_pid_path"
    [[ $pid =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null && {
        _tv=1
        _tt="Recording (pid $pid)"
    }
}

tray_state_mpd() {
    local song="" state=""
    _tv=0 _tc=$white _tt="MPD: stopped"
    _tm="Open MPD!\"$_tray_cmd\" $ST_MPD 1|Volume +!\"$_tray_cmd\" $ST_MPD 4|Volume -!\"$_tray_cmd\" $ST_MPD 5|Stop MPD!\"$_tray_cmd\" $ST_MPD 2|rmpc!\"$_tray_cmd\" $ST_MPD 3"

    # 文件存在 = MPD 可达 (daemon 连不上会删掉); 空文件 = 还没收到 idle 事件
    [ -f "$mpd_status_path" ] || return 0
    IFS='|' read -r song state <"$mpd_status_path"
    _tv=1
    if [[ $state == playing ]]; then
        _tc=$blue
        _tray_esc "${song:-unknown}"
        _tt="Playing: $_tray_text"
    else
        _tray_esc "$song"
        _tt="MPD: ${state:-paused}${_tray_text:+: $_tray_text}"
    fi
}

tray_state_docker() {
    local running total unhealthy restarting
    _tv=0 _tc=$white _tt="Docker"
    _tm="Container list!\"$_tray_cmd\" $ST_DOCKER 1|Monitor!\"$_tray_cmd\" $ST_DOCKER 3"

    [ -f "$docker_count_path" ] || return 0
    read -r running total unhealthy restarting <"$docker_count_path"
    [[ $running =~ ^[0-9]+$ ]] || return 0

    _tv=1
    ((running > 0)) && _tc=$blue
    ((restarting > 0)) && _tc=$yellow
    ((unhealthy > 0)) && _tc=$red
    _tt="Docker: $running/${total:-0} running"
    ((unhealthy > 0)) && _tt+=", $unhealthy unhealthy"
    ((restarting > 0)) && _tt+=", $restarting restarting"
}

tray_state() {
    _tv=0 _tc=$white _tt="" _tm=""
    case "$1" in
    mail) tray_state_mail ;;
    rss) tray_state_rss ;;
    notify) tray_state_notify ;;
    proxy) tray_state_proxy ;;
    screencast) tray_state_screencast ;;
    mpd) tray_state_mpd ;;
    docker) tray_state_docker ;;
    esac
}

# ---- 进程管理 / 推送 ----

tray_spawn() {
    local key=$1
    local fifo="$TRAY_FIFO_DIR/$key.fifo" fd

    # 重生时先关掉旧写端, 避免 fd 泄漏
    [ -n "${TRAY_FD[$key]:-}" ] && eval "exec ${TRAY_FD[$key]}>&-"

    rm -f "$fifo"
    mkfifo "$fifo" || return 1
    # read-write 常开: 写端永不 EOF, 无读端时写也不会阻塞 (缓冲 64K 足够)
    exec {fd}<>"$fifo" || return 1
    TRAY_FD[$key]=$fd

    # 子进程关掉锁 fd 9 (否则常驻 yad 会永久占锁) 和本 FIFO 的写端。
    # --name/--class 才会写进 WM_CLASS (exec -a 只改 argv[0], GTK 仍报
    # yad/Yad); dwm 读 res_name, 所以 --name 是必需的, --class 保持一致。
    # 这样 dwm 按类名在 tray_order 里逐个排名, 而不是共用 "..." 一个槽。
    ( DWM_TRAY_KEY=$key exec "$TRAY_YAD" \
        --notification --listen --no-middle --hidden \
        --name="dwm-tray-$key" --class="dwm-tray-$key" \
        --command="\"$_tray_cmd\" ${TRAY_ST[$key]} 1" \
        --text="dwm" <"$fifo" {fd}>&- 9>&- ) &
    TRAY_PID[$key]=$!
}

tray_ensure() {
    local key=$1 pid=${TRAY_PID[$key]:-}
    [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && return 0
    tray_spawn "$key" || return 1
    unset 'TRAY_LAST[$key]' 'TRAY_ICON_RETRY[$key]' # 新进程没有历史状态, 下一轮全量重推
    # 刚 spawn 的 yad 还没 dock 完, 这一轮推过去会被丢掉 (实测 icon: 丢失退化
    # 成应用图标), 让调用方本轮跳过, 下一 tick 再推
    return 1
}

tray_send() { # <key> <batch: 多行命令>
    local key=$1 fd=${TRAY_FD[$key]:-}
    [ -n "$fd" ] || return 0
    [ -n "${TRAY_DEBUG:-}" ] && printf 'tray[%s] %s\n' "$key" "$2" >&2
    # 必须一次写完: yad 按读到的一批行应用命令, 分多次写会让 tooltip/menu 落到
    # 不同事件循环轮次; visible:true 之后的 icon: 还要等 dock 握手, 由下一次
    # tick 的补推兜底 (见 tray_tick)
    printf '%s\n' "$2" >&"$fd"
}

tray_tick() {
    local key state icon was_visible
    for key in "${TRAY_KEYS[@]}"; do
        tray_ensure "$key" || continue
        tray_state "$key"

        was_visible=0
        [ -n "${TRAY_LAST[$key]:-}" ] && was_visible=${TRAY_LAST[$key]%%|*}

        state="$_tv|$_tc|$_tt|$_tm"
        if [ "$state" = "${TRAY_LAST[$key]:-}" ]; then
            # 补推图标: yad 只在 visible && embedded 时才应用 icon:
            # (notification.c 的 set_icon 守卫)。刚 spawn/刚显示的 yad 在同一批
            # 里 visible:true 之后还没完成 dock 握手, icon: 被静默丢弃并停在 yad
            # 应用图标 (绿色爪印); 状态没变就不会再推, 于是爪印一直留着 ——
            # 切主题 (restart_tray) 后图标变爪印就是这条路径。下一 tick 必然
            # 已 embedded, 所以这里补推一次 (只在隐藏→显示后的第一个 tick)。
            if ((_tv)) && ((${TRAY_ICON_RETRY[$key]:-0} > 0)); then
                if icon=$(tray_icon "${TRAY_GLYPH[$key]}" "$_tc"); then
                    tray_send "$key" "icon:$icon"
                fi
                unset 'TRAY_ICON_RETRY[$key]'
            fi
            continue
        fi
        TRAY_LAST[$key]=$state

        if ((_tv)); then
            # 同一批里先 visible 再 icon: 隐藏的 yad 会丢弃 icon, 两者必须同批;
            # dock 握手的竞态由下一 tick 的补推兜住 (见上)
            local batch="visible:true"
            if icon=$(tray_icon "${TRAY_GLYPH[$key]}" "$_tc"); then
                batch+=$'\n'"icon:$icon"
            fi
            batch+=$'\n'"tooltip:${_tt//$'\n'/ }"
            batch+=$'\n'"menu:${_tm//$'\n'/ }"
            tray_send "$key" "$batch"
            # 隐藏→显示 (或新 spawn) 的这一批可能输掉 dock 竞态, 下一个 tick 补推
            if [ "$was_visible" != "1" ]; then
                TRAY_ICON_RETRY[$key]=1
            fi
        else
            tray_send "$key" "visible:false"
            unset 'TRAY_ICON_RETRY[$key]'
        fi
    done
}

tray_cleanup() {
    local key pid
    for key in "${TRAY_KEYS[@]}"; do
        pid=${TRAY_PID[$key]:-}
        [ -n "$pid" ] && kill "$pid" 2>/dev/null
        [ -n "${TRAY_FD[$key]:-}" ] && eval "exec ${TRAY_FD[$key]}>&-" 2>/dev/null
    done
    rm -f "$TRAY_FIFO_DIR"/*.fifo 2>/dev/null
}

# 预渲染 (首次几秒, 之后命中缓存): 图标文件和 hicolor 缓存必须在 yad dock 之前就绪
tray_prewarm() {
    local key color
    for key in "${TRAY_KEYS[@]}"; do
        for color in ${TRAY_COLORS[$key]}; do
            tray_icon "${TRAY_GLYPH[$key]}" "$color" >/dev/null || true
        done
    done
}

main() {
    mkdir -p "$TRAY_FIFO_DIR" "${TRAY_LOCK%/*}" 2>/dev/null
    exec 9>"$TRAY_LOCK" || exit 1
    flock -n 9 || exit 0 # 已有实例: 静默退出
    # TERM/HUP 必须 cleanup 后真正退出: 只挂 cleanup 的话 bash 会继续跑循环,
    # 表现为 launch restart 杀不掉旧实例 (锁在旧进程手里, 新实例秒退)
    trap 'tray_cleanup; exit 0' TERM INT HUP
    trap tray_cleanup EXIT

    tray_prewarm

    local key
    for key in "${TRAY_KEYS[@]}"; do tray_spawn "$key"; done
    # 等 GTK 把 7 个图标都 dock 完; 早推的 visible/icon 会被静默丢弃
    sleep 0.5

    while :; do
        tray_tick
        sleep "$TRAY_INTERVAL"
    done
}

[ "${DWM_TRAY_NO_DAEMON:-0}" = "1" ] || main "$@"
