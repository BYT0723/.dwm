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
#
# 每个 key 的配置分散在下面四张表, 加/改图标时按需同步:
#   TRAY_ICON          图标源 (图片路径, 或 mpd 的 `glyph:` 字形)
#   TRAY_ICON_VARIANTS 会随状态换图的 key (目前只有 proxy) 的备选源
#   TRAY_COLORS        该 key 可能用到的状态色 (prewarm 据此预渲染)
#   TRAY_ST            dwm-statuscmd.sh 的 ST 块 id (点击/菜单命令的第一个参数)
#   TRAY_MENU          右键菜单 (由下方 `tray_menu <key> ...` 声明构建)
TRAY_KEYS=(mail rss notify proxy screencast mpd docker)
# ---- 图标源 ----
# 通用图标一律取**当前** icon-theme 的图 (gsettings 管理的那个, 即 theme.sh 设的),
# 名字用 freedesktop 通用名并在需要时给备选 (`a,b`), 沿主题的 Inherits 链回退,
# 这样换主题/换发行版都不会因为某个 Papirus 专有名缺失而掉图。
# 品牌图标 (dae / sing-box / docker) 不跟着主题走, 用仓库 assets 里的 svg。
# 主题图标不保证声明 currentColor, 所以默认一律按状态色染色; 只有 `raw:` 前缀的
# 源 (彩色品牌稿) 保持原色。

# 图标根目录 (XDG 顺序), 只算一次
TRAY_ICON_ROOTS=("${XDG_DATA_HOME:-$HOME/.local/share}/icons" "$HOME/.icons")
_read_icon_roots() {
    # IFS 默认不含 ':', 必须显式设成 ':' 才能按 XDG 规范拆多目录
    local IFS=: dir
    for dir in ${XDG_DATA_DIRS:-/usr/local/share:/usr/share}; do
        TRAY_ICON_ROOTS+=("$dir/icons")
    done
}
_read_icon_roots

# 当前图标主题: gsettings (theme.sh 改的就是它) → ~/.xsettingsd → hicolor
tray_current_theme() {
    local theme
    theme=$(gsettings get org.gnome.desktop.interface icon-theme 2>/dev/null)
    theme=${theme//\'/}
    if [ -z "$theme" ]; then
        theme=$(sed -n 's/^Net\/IconThemeName "\(.*\)"$/\1/p' \
            "${XDG_CONFIG_HOME:-$HOME/.config}/xsettingsd" 2>/dev/null)
    fi
    printf '%s\n' "${theme:-hicolor}"
}

tray_theme_dir() { # <主题名> → 主题目录
    local theme=$1 base
    for base in "${TRAY_ICON_ROOTS[@]}"; do
        if [ -f "$base/$theme/index.theme" ]; then
            printf '%s\n' "$base/$theme"
            return 0
        fi
    done
    return 1
}

tray_theme_chain() { # <主题名> [深度] → 主题名 + 它的 Inherits 链 (深度上限 3)
    local theme=$1 depth=${2:-0} dir inherits name
    [ "$depth" -gt 3 ] && return 0
    printf '%s\n' "$theme"
    dir=$(tray_theme_dir "$theme") || return 0
    inherits=$(awk -F= '/^Inherits=/{print $2; exit}' "$dir/index.theme")
    local IFS=,
    for name in ${inherits:-}; do
        tray_theme_chain "$name" $((depth + 1))
    done
}

tray_theme_dirs() { # <主题目录> <尺寸> → 该主题声明的图标目录, 目标尺寸 > 16px/矢量 > 其余
    local index=$1/index.theme list dir hi="" mid="" lo=""
    [ -f "$index" ] || return 1
    list=$(awk -F= '/^Directories=/{print $2; exit}' "$index")
    for dir in ${list//,/ }; do
        case "/$dir/" in
        */${2}x${2}/* | */$2/*) hi+="$dir " ;;
        */16x16/* | */16/* | */scalable/* | */symbolic/*) mid+="$dir " ;;
        *) lo+="$dir " ;;
        esac
    done
    printf '%s %s %s' "$hi" "$mid" "$lo"
}

tray_theme_find() { # <主题目录> <名字> <尺寸> → 图标文件
    # 调用方可能改过 IFS (逗号), 这里按空格分词, 必须显式还原默认值
    local IFS=$' \t\n'
    local dir=$1 name=$2 size=$3 sub char ext file
    for sub in $(tray_theme_dirs "$dir" "$size"); do
        for char in "$name" "$name-symbolic"; do
            for ext in svg png; do
                file="$dir/$sub/$char.$ext"
                if [ -f "$file" ]; then
                    printf '%s\n' "$file"
                    return 0
                fi
            done
        done
    done
    return 1
}

tray_src() { # <名字[,备选名...]>[@尺寸] → 图标文件 (找不到打警告并返回 1)
    local spec=$1 size=${1##*@} theme dir name file
    [[ $size =~ ^[0-9]+$ ]] || size=16
    local IFS=, candidates
    candidates=(${spec%@*})
    IFS=$' \t\n' # 恢复默认, 否则嵌套函数按空格分词会失效
    for theme in $(tray_theme_chain "$TRAY_ICON_THEME"); do
        dir=$(tray_theme_dir "$theme") || continue
        for name in "${candidates[@]}"; do
            file=$(tray_theme_find "$dir" "$name" "$size") && {
                printf '%s\n' "$file"
                return 0
            }
        done
    done
    printf 'dwm-tray: icon "%s" (%spx) not found in theme %s\n' "${candidates[*]}" "$size" "$TRAY_ICON_THEME" >&2
    return 1
}

TRAY_ICON_THEME=${TRAY_ICON_THEME:-$(tray_current_theme)}
# 品牌 logo: raw: 前缀表示不染色 (保持原色), 三处 (TRAY_ICON / _ti / prewarm 变体)
# 必须用同一个字符串, 否则运行时会渲染出 prewarm 没预热的文件 (见下)
TRAY_PROXY_ICON_DAE="raw:$WORK_DIR/assets/dae.svg"
TRAY_PROXY_ICON_SINGBOX="raw:$WORK_DIR/assets/sing-box.svg"
# mail 取 22px 目录: 16px 源的信封画满 16x12 且左右贴边 (缩到 16px 后边缘被裁),
# 视觉上比同为 16px 的铃铛大一圈; 22px 源缩放后是 14x12, 四周留 1px 余量
declare -A TRAY_ICON=(
    [mail]=$(tray_src mail-unread,mail-message-new@22)
    [rss]=$(tray_src application-rss+xml,feed-subscribe,internet-feed)
    [notify]=$(tray_src notifications,preferences-system-notifications,notification-active@22)
    [proxy]="$TRAY_PROXY_ICON_DAE"
    [screencast]=$(tray_src media-record,camera-video)
    [mpd]=$'glyph:\uf001' # Nerd Font 音符 (fa-music)
    [docker]="$WORK_DIR/assets/docker-symbolic.svg"
)
# 一个 key 的状态可能对应多个图标源 (proxy: 谁在跑就用谁的 logo, 与 module.sh
# 的 Proxy 入口同一优先级 dae > sing-box); prewarm 必须把它们全部渲染好, 否则
# 运行中首次推送会触发 hicolor 缓存刷新, 正在 dock 的 GTK 拿不到新图
declare -A TRAY_ICON_VARIANTS=(
    [proxy]="$TRAY_PROXY_ICON_DAE $TRAY_PROXY_ICON_SINGBOX"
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

# key → dwm-statuscmd.sh 的 ST 块 id (点击与菜单命令的第一个参数)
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

# ---- 交互: 左键 / 右键菜单 ----
# yad 的 GtkStatusIcon 只有两个可编程入口, 两者最终都调
#   dwm-statuscmd.sh <ST_ID> <动作码>
# 与状态栏点击共用同一张命令表 (dwm-statuscmd.sh 里的 actions, left=1 等)。
#
#   左键 → yad 启动参数 --command (dock 时取一次)。不能改成运行时 action:
#          推送批次在 yad 隐藏/未 dock 时会被丢弃, 丢了就永久失效 (首版踩过,
#          表现为左键完全没反应)
#   右键 → --listen 下推送的 `menu:` 多行, 每行 `标签!命令`, 行间用 `|` 分隔
declare -A TRAY_ACT=(
    [left]=1
    [middle]=2
    [right]=3
    [scroll-up]=4
    [scroll-down]=5
)

# 右键菜单: 每个 key 一行 `tray_menu <key> <标签> <动作> [<标签> <动作> ...]`
# 菜单是静态的 → 加载时构建一次存进 TRAY_MENU, tray_state 每轮直接取用
declare -A TRAY_MENU=()

_tray_entry() { # <key> <标签> <动作> → $_tray_item (yad 菜单项)
    local key=$1 label=$2 action=$3
    printf -v _tray_item '%s!"%s" %s %s' "$label" "$_tray_cmd" "${TRAY_ST[$key]}" "${TRAY_ACT[$action]}"
}

tray_menu() { # <key>[:<variant>] <标签> <动作> [<标签> <动作> ...]
    local name=$1 key=${1%%:*} out="" label action
    shift
    while (($# >= 2)); do
        label=$1 action=$2
        if [ -z "${TRAY_ACT[$action]:-}" ]; then
            printf 'dwm-tray: unknown action "%s" in menu for %s\n' "$action" "$name" >&2
            return 1
        fi
        _tray_entry "$key" "$label" "$action"
        out+="$_tray_item|"
        shift 2
    done
    TRAY_MENU[$name]=${out%|}
}

tray_menu mail "Open Thunderbird" left "Aerc" right
tray_menu rss "Notify" left "Reader" right
tray_menu notify "Pop all" left "Notification center" right
tray_menu proxy "Proxy menu" left "Runtime status" right
# proxy 的右键菜单跟图标一样按在跑的 daemon 选 (见 tray_state_proxy): dae 的右键
# 是运行时指标, sing-box 的右键是 Clash 面板, 标签必须与各自行为一致
tray_menu proxy:sing-box "Node selection" left "Web UI" right
tray_menu screencast "Screencast menu" left "Stop recording" right
tray_menu mpd "Open MPD" left "Volume +" scroll-up "Volume -" scroll-down \
    "Stop MPD" middle "rmpc" right
tray_menu docker "Container list" left "Monitor" right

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
}

tray_state_rss() {
    local unread=0
    [ -r "$rss_unread_path" ] && read -r unread <"$rss_unread_path"
    [[ $unread =~ ^[0-9]+$ ]] || unread=0
    _tv=0 _tc=$yellow _tt="RSS: no unread"
    ((unread > 0)) && _tv=1 _tt="RSS: $unread unread"
}

tray_state_notify() {
    local unread
    _tv=0 _tc=$yellow _tt="Notifications: 0"

    # dunstctl 走 D-Bus, dunst 卡住会一直等; 限时并校验输出 (同 bar 版)
    unread=$(timeout 1 dunstctl count history 2>/dev/null)
    [[ $unread =~ ^[0-9]+$ ]] || return 0
    _tt="Notifications: $unread"
    ((unread > 0)) && _tv=1
}

tray_state_proxy() {
    local dae="" singbox="" key value
    _tv=0 _tc=$white _tt="proxy: not running"

    if [ -f "$proxy_state_path" ]; then
        while IFS='=' read -r key value; do
            case "$key" in
            dae) dae=$value ;;
            sing-box) singbox=$value ;;
            esac
        done <"$proxy_state_path"

        if [[ $dae == suspended ]]; then
            _tv=1 _tc=$yellow _tt="dae: suspended" _ti=$TRAY_PROXY_ICON_DAE
        elif [[ $dae == running || $dae == unknown ]]; then
            _tv=1 _tc=$white _tt="dae: ${dae:-unknown}" _ti=$TRAY_PROXY_ICON_DAE
        elif [[ $singbox == running ]]; then
            _tv=1 _tc=$white _tt="sing-box: running" _ti=$TRAY_PROXY_ICON_SINGBOX
            _tm=${TRAY_MENU[proxy:sing-box]:-$_tm}
        fi
        return 0
    fi

    # 缓存尚未建立 (daemon 未起) → 回退进程探测, 图标与菜单按探测到的 daemon 选
    if pgrep -x dae >/dev/null; then
        _tv=1 _tt="proxy: running" _ti=$TRAY_PROXY_ICON_DAE
    elif pgrep -x sing-box >/dev/null; then
        _tv=1 _tt="proxy: running" _ti=$TRAY_PROXY_ICON_SINGBOX
        _tm=${TRAY_MENU[proxy:sing-box]:-$_tm}
    fi
}

tray_state_screencast() {
    local pid=""
    _tv=0 _tc=$red _tt="Recording"

    [ -r "$screencast_pid_path" ] && read -r pid <"$screencast_pid_path"
    [[ $pid =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null && {
        _tv=1
        _tt="Recording (pid $pid)"
    }
}

tray_state_mpd() {
    local song="" state=""
    _tv=0 _tc=$white _tt="MPD: stopped"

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
    _tv=0 _tc=$white _tt="" _ti=""
    _tm=${TRAY_MENU[$1]:-}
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
        --command="\"$_tray_cmd\" ${TRAY_ST[$key]} ${TRAY_ACT[left]}" \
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

        # 图标源也进比较键: proxy 换 daemon 时文本一般也变, 但不依赖这个巧合
        state="$_tv|$_tc|$_tt|$_tm|${_ti:-}"
        if [ "$state" = "${TRAY_LAST[$key]:-}" ]; then
            # 补推图标: yad 只在 visible && embedded 时才应用 icon:
            # (notification.c 的 set_icon 守卫)。刚 spawn/刚显示的 yad 在同一批
            # 里 visible:true 之后还没完成 dock 握手, icon: 被静默丢弃并停在 yad
            # 应用图标 (绿色爪印); 状态没变就不会再推, 于是爪印一直留着 ——
            # 切主题 (restart_tray) 后图标变爪印就是这条路径。下一 tick 必然
            # 已 embedded, 所以这里补推一次 (只在隐藏→显示后的第一个 tick)。
            if ((_tv)) && ((${TRAY_ICON_RETRY[$key]:-0} > 0)); then
                if icon=$(tray_icon "${_ti:-${TRAY_ICON[$key]}}" "$_tc"); then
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
            if icon=$(tray_icon "${_ti:-${TRAY_ICON[$key]}}" "$_tc"); then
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
    local key color src
    for key in "${TRAY_KEYS[@]}"; do
        for src in ${TRAY_ICON_VARIANTS[$key]:-${TRAY_ICON[$key]}}; do
            for color in ${TRAY_COLORS[$key]}; do
                tray_icon "$src" "$color" >/dev/null || true
            done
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
