#!/usr/bin/env bash
# systray 状态图标回归测试:
#   A. tools/tray-icon.sh: 渲染缓存命中不重复调 magick、颜色变化换文件、缺字体失败
#   B. mail / rss / notify 状态与 tick 推送 (含 dunstctl 卡死限时)
#   C. proxy: 缓存解析 + suspended 黄 + 空缓存隐藏 + 无缓存回退 pgrep
#   D. screencast: pid 存活/消失
#   E. mpd: playing 蓝 / paused 白 / 缓存缺失隐藏 / 菜单转发 1,2,3,4,5
#   F. docker: 单图标配色优先级 + 计数 tooltip + 缓存缺失隐藏
#   G. 进程/推送: spawn 参数、首次推送顺序、状态不变不重推、子进程重生、清理
#   H. 生命周期: TERM 必须让 daemon 真正退出并带走全部 yad (不能只 cleanup)
#
# 背景: 7 个纯指示器从 dwm 状态栏搬到 XEMBED systray (yad --notification),
# 用 visible: 切显隐以保持托盘顺序; 点击继续走 dwm-statuscmd.sh.
# 运行: bash tests/dwm-tray_test.sh

set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

TMPBIN=$(mktemp -d)
TMPD=$(mktemp -d)
export YAD_LOG_DIR="$TMPD/yad"
mkdir -p "$YAD_LOG_DIR"
trap 'rm -rf "$TMPBIN" "$TMPD"' EXIT

# ---- mock 工具 ----
printf '#!/bin/sh\n' >"$TMPBIN/xrdb"
printf '#!/bin/sh\nexit 1\n' >"$TMPBIN/pgrep"

# magick: 记录调用次数, 把最后一个参数 (png:<path>) 落成文件
cat >"$TMPBIN/magick" <<'EOF'
#!/bin/bash
echo x >>"${MAGICK_COUNT:-/dev/null}"
printf '%s\n' "$*" >>"${MAGICK_ARGS:-/dev/null}"
last="${@: -1}"
out="${last#png:}"
printf 'PNG' >"$out"
EOF
# gtk-update-icon-cache: 记录刷新次数
cat >"$TMPBIN/gtk-update-icon-cache" <<'EOF'
#!/bin/sh
echo x >>"${ICON_CACHE_COUNT:-/dev/null}"
EOF

# yad: 按 DWM_TRAY_KEY 分文件记录 argv + stdin 收到的命令
cat >"$TMPBIN/yad" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >"$YAD_LOG_DIR/$DWM_TRAY_KEY.argv"
echo $$ >"$YAD_LOG_DIR/$DWM_TRAY_KEY.pid"
exec cat >>"$YAD_LOG_DIR/$DWM_TRAY_KEY.log"
EOF

# dunstctl: 数字 / 卡死 / 脏值
cat >"$TMPBIN/dunstctl" <<'EOF'
#!/bin/sh
case "${MOCK_DUNSTCTL:-0}" in
hang) sleep 8 ;;
*) printf '%s\n' "${MOCK_DUNSTCTL:-0}" ;;
esac
EOF
chmod +x "$TMPBIN"/*

export PATH="$TMPBIN:$PATH"
export MAGICK_COUNT="$TMPD/magick.count"
export MAGICK_ARGS="$TMPD/magick.args"

# 图标主题 fixture: 当前主题 TestTheme (Inherits=BaseTheme), 只用 freedesktop 通用名
export XDG_DATA_HOME="$TMPD/xdg"
export TRAY_ICON_THEME=TestTheme
mk_theme() { # <主题> <继承 (空串=无)> <Directories>
    local theme=$1 inherits=$2 dirs=$3 dir
    mkdir -p "$XDG_DATA_HOME/icons/$theme"
    {
        printf '[Icon Theme]\nName=%s\n' "$theme"
        [ -n "$inherits" ] && printf 'Inherits=%s\n' "$inherits"
        printf 'Directories=%s\n' "$dirs"
        for dir in ${dirs//,/ }; do
            printf '\n[%s]\nSize=16\nType=Fixed\n' "$dir"
        done
    } >"$XDG_DATA_HOME/icons/$theme/index.theme"
}
mk_theme TestTheme BaseTheme 16x16/status,22x22/status
mk_theme BaseTheme "" 16x16/status
for dir in 16x16/status 22x22/status; do
    mkdir -p "$XDG_DATA_HOME/icons/TestTheme/$dir"
    for n in mail-unread notifications media-record; do
        printf '<svg fill="currentColor"/>' >"$XDG_DATA_HOME/icons/TestTheme/$dir/$n.svg"
    done
done
mkdir -p "$XDG_DATA_HOME/icons/BaseTheme/16x16/status"
printf '<svg fill="currentColor"/>' >"$XDG_DATA_HOME/icons/BaseTheme/16x16/status/application-rss+xml.svg"
# glyph 源用的假字体 (存在即可; 设了 TRAY_FONT 就不走 fc-match)
printf 'font' >"$TMPD/font.ttf"
export TRAY_FONT="$TMPD/font.ttf"
export TRAY_CACHE_DIR="$TMPD/cache"
export TRAY_ICON_THEME_DIR="$TMPD/icons/hicolor"
export TRAY_ICON_CACHE_BIN="$TMPBIN/gtk-update-icon-cache"
export ICON_CACHE_COUNT="$TMPD/icon-cache.count"
export TRAY_FIFO_DIR="$TMPD/fifo"
export TRAY_LOCK="$TMPD/tray.lock"
export YAD_LOG_DIR
export DWM_TRAY_NO_DAEMON=1

source "$REPO/dwm-tray.sh"

# 状态函数用到的颜色/路径
white=W yellow=Y red=R blue=B black=K
mail_unread_path="$TMPD/mail-unread"
rss_unread_path="$TMPD/rss-unread"
proxy_state_path="$TMPD/proxy-state"
mpd_status_path="$TMPD/mpd-status"
docker_count_path="$TMPD/docker-count"
screencast_pid_path="$TMPD/screencaster_pid"

fail=0
pass=0
ok() {
    pass=$((pass + 1))
    printf '  ok   %s\n' "$1"
}
no() {
    fail=$((fail + 1))
    printf '  FAIL %s\n' "$1"
}
check() { if eval "$2"; then ok "$1"; else no "$1"; fi; }

expect() { # <name> <actual> <expected>
    if [[ $2 == "$3" ]]; then ok "$1"; else no "$1 (got: '$2' want: '$3')"; fi
}
contains() { # <name> <haystack> <needle>
    if [[ $2 == *"$3"* ]]; then ok "$1"; else no "$1 (got: '$2')"; fi
}

# 读某个 key 的推送日志, 等 mock yad 把 fifo 里的命令读净
log_of() { cat "$YAD_LOG_DIR/$1.log" 2>/dev/null; }
wait_log() { # <key> <needle> [超时 10ms 次数]
    local key=$1 needle=$2 n=${3:-100}
    while ((n-- > 0)); do
        [[ $(log_of "$key") == *"$needle"* ]] && return 0
        sleep 0.01
    done
    return 1
}

# ================= A. 图标渲染 =================
echo "A. tray-icon"
src="${TRAY_ICON[mail]}"
: >"$MAGICK_COUNT"
: >"$MAGICK_ARGS"
: >"$ICON_CACHE_COUNT"
p=$(tray_icon "$src" "$white")
check "A1 返回图标名 (无路径分隔符)" '[[ $p != */* ]]'
check "A2 16px/32px 各一份 PNG 落在 hicolor" \
    '[[ -f $TRAY_ICON_THEME_DIR/16x16/apps/$p.png && -f $TRAY_ICON_THEME_DIR/32x32/apps/$p.png ]]'
n=$(wc -l <"$MAGICK_COUNT")
expect "A3 首次渲染每个尺寸各调一次 magick" "$n" "2"
n=$(wc -l <"$ICON_CACHE_COUNT")
expect "A4 新图标只刷新一次缓存" "$n" "1"
p2=$(tray_icon "$src" "$white")
expect "A5 同参数命中缓存" "$p2" "$p"
n=$(wc -l <"$MAGICK_COUNT")
expect "A6 命中缓存不重复调用 magick" "$n" "2"
p3=$(tray_icon "$src" "$yellow")
check "A7 换颜色生成不同图标" '[[ $p3 != $p ]]'
n=$(wc -l <"$MAGICK_COUNT")
expect "A8 新颜色重新渲染两个尺寸" "$n" "4"
check "A9 目标色进 magick 调用 (染色而非原图色)" 'grep -qF -- "-fill $yellow -colorize 100" "$MAGICK_ARGS"'
out=$(tray_icon "$TMPD/nope.svg" "$white" 2>/dev/null)
rc=$?
expect "A10 缺图标源: 返回 1 且无输出" "$rc:$out" "1:"
# glyph: 源 (mpd 用 Nerd Font 音符, 不换图片)
: >"$MAGICK_ARGS"
g1=$(tray_icon "glyph:X" "$blue")
check "A11 glyph 源返回图标名" '[[ -n $g1 && $g1 != */* ]]'
check "A12 glyph 源走 magick label (带 -font/-pointsize)" \
    'grep -q -- "-pointsize" "$MAGICK_ARGS" && grep -q -- "-font" "$MAGICK_ARGS"'
check "A13 glyph 两个尺寸都渲染" '[[ -f $TRAY_ICON_THEME_DIR/16x16/apps/$g1.png && -f $TRAY_ICON_THEME_DIR/32x32/apps/$g1.png ]]'
out=$(TRAY_FONT="$TMPD/nope.ttf" tray_icon "glyph:X" "$blue" 2>/dev/null)
rc=$?
expect "A14 glyph 缺字体: 返回 1 且无输出" "$rc:$out" "1:"
check "A15 dwm-tray 的 mpd 仍是 glyph 源" 'grep -q "mpd.*glyph:" "$REPO/dwm-tray.sh"' 
# 染色策略: 默认一律染色 (icon-theme 图不保证声明 currentColor), raw: 前缀才保留原色
printf '<svg fill="#123456"/>' >"$TMPD/brand.svg"
: >"$MAGICK_ARGS"
r1=$(tray_icon "$TMPD/brand.svg" "$white")
check "A16 默认染色 (magick 带 -colorize)" 'grep -q -- "-colorize" "$MAGICK_ARGS"'
: >"$MAGICK_ARGS"
r2=$(tray_icon "raw:$TMPD/brand.svg" "$white")
check "A17 raw: 前缀保留原色 (无 -colorize)" '! grep -q -- "-colorize" "$MAGICK_ARGS"'
check "A18 raw 与染色版是不同文件" '[[ $r1 != $r2 ]]'
before=$(wc -l <"$MAGICK_COUNT")
r3=$(tray_icon "raw:$TMPD/brand.svg" "$yellow")
after=$(wc -l <"$MAGICK_COUNT")
expect "A19 raw: 颜色不进缓存键" "$r3" "$r2"
expect "A20 raw: 换颜色不重新渲染" "$((after - before))" "0"

expect "A21 通用名从当前主题解析 (mail 取 22px 目录)" "${TRAY_ICON[mail]}" \
    "$XDG_DATA_HOME/icons/TestTheme/22x22/status/mail-unread.svg"
expect "A22 沿 Inherits 链回退 (BaseTheme 提供 application-rss+xml)" "${TRAY_ICON[rss]}" \
    "$XDG_DATA_HOME/icons/BaseTheme/16x16/status/application-rss+xml.svg"
expect "A23 notify 取 22px 目录" "${TRAY_ICON[notify]}" \
    "$XDG_DATA_HOME/icons/TestTheme/22x22/status/notifications.svg"
expect "A24 @22 选 22px 目录" "$(tray_src notifications@22)" \
    "$XDG_DATA_HOME/icons/TestTheme/22x22/status/notifications.svg"
expect "A25 名字备选: 首选不存在时用次选" "$(tray_src nope,mail-unread)" \
    "$XDG_DATA_HOME/icons/TestTheme/16x16/status/mail-unread.svg"
out=$(TRAY_ICON_THEME=NoSuchTheme tray_src notifications 2>&1)
rc=$?
expect "A26 主题不存在: 返回 1" "$rc" "1"
check "A27 stderr 指出名字与主题" '[[ $out == *"not found in theme NoSuchTheme"* ]]'
# XDG_DATA_DIRS 必须按 ':' 拆分 (bash 默认 IFS 不含 ':', 曾整串当一个目录)
mkdir -p "$TMPD/xdg2/icons/OtherTheme/16x16/status"
printf '[Icon Theme]\nName=OtherTheme\nDirectories=16x16/status\n\n[16x16/status]\nSize=16\n' \
    >"$TMPD/xdg2/icons/OtherTheme/index.theme"
printf '<svg fill="currentColor"/>' >"$TMPD/xdg2/icons/OtherTheme/16x16/status/foo.svg"
out=$(XDG_DATA_HOME=/nonexistent XDG_DATA_DIRS="$TMPD/xdg2:/nonexistent" bash -c '
    export DWM_TRAY_NO_DAEMON=1
    source "$1/dwm-tray.sh" 2>/dev/null
    printf "%s\n" "${TRAY_ICON_ROOTS[@]}"' _ "$REPO")
contains "A28 XDG_DATA_DIRS 多目录按 ':' 拆分" "$out" "$TMPD/xdg2/icons"
printf '#!/bin/sh\necho "'"'"'MockTheme'"'"'"\n' >"$TMPBIN/gsettings"
chmod +x "$TMPBIN/gsettings"
expect "A29 当前主题取自 gsettings" "$(tray_current_theme)" "MockTheme"

# ================= B. mail / rss / notify =================
echo "B. mail/rss/notify"
rm -f "$mail_unread_path" "$rss_unread_path"
tray_state mail
expect "B1 缺缓存 → 隐藏" "$_tv" "0"
printf 'abc\n' >"$mail_unread_path"
tray_state mail 2>/dev/null
expect "B2 脏值 → 隐藏且无 stderr" "$_tv" "0"
printf '3\n' >"$mail_unread_path"
tray_state mail
expect "B3 unread=3 → 可见" "$_tv" "1"
expect "B4 tooltip 带计数" "$_tt" "Mail: 3 unread"
expect "B5 颜色黄" "$_tc" "$yellow"
contains "B6 菜单转发 ST_MAIL 1" "$_tm" "$ST_MAIL 1"
contains "B7 菜单转发 ST_MAIL 3" "$_tm" "$ST_MAIL 3"
printf '0\n' >"$mail_unread_path"
tray_state mail
expect "B8 unread=0 → 隐藏" "$_tv" "0"

printf '5\n' >"$rss_unread_path"
tray_state rss
expect "B9 rss=5 → 可见" "$_tv" "1"
expect "B10 rss tooltip" "$_tt" "RSS: 5 unread"

MOCK_DUNSTCTL=4 tray_state notify
expect "B11 notify=4 → 可见" "$_tv" "1"
expect "B12 notify tooltip" "$_tt" "Notifications: 4"
MOCK_DUNSTCTL=0 tray_state notify
expect "B13 notify=0 → 隐藏" "$_tv" "0"
start=$SECONDS
MOCK_DUNSTCTL=hang tray_state notify 2>/dev/null
elapsed=$((SECONDS - start))
check "B14 dunstctl 卡死时限时返回 (${elapsed}s)" '((elapsed <= 2))'

# ================= C. proxy =================
echo "C. proxy"
rm -f "$proxy_state_path"
tray_state proxy
expect "C1 无缓存且无进程 → 隐藏" "$_tv" "0"
printf 'dae=running\n' >"$proxy_state_path"
tray_state proxy
expect "C2 dae running → 可见" "$_tv" "1"
expect "C3 dae running 白色" "$_tc" "$white"
expect "C3b dae running → dae 图标" "$_ti" "$TRAY_PROXY_ICON_DAE"
expect "C3c dae running → dae 的右键菜单" "$_tm" "${TRAY_MENU[proxy]}"
printf 'dae=suspended\n' >"$proxy_state_path"
tray_state proxy
expect "C4 dae suspended → 黄色" "$_tc" "$yellow"
expect "C4b dae suspended → 仍是 dae 图标" "$_ti" "$TRAY_PROXY_ICON_DAE"
printf 'sing-box=running\n' >"$proxy_state_path"
tray_state proxy
expect "C5 sing-box running → 可见" "$_tv" "1"
expect "C5b sing-box running → sing-box 图标" "$_ti" "$TRAY_PROXY_ICON_SINGBOX"
expect "C5c sing-box running → 右键菜单换成 sing-box 的" "$_tm" "${TRAY_MENU[proxy:sing-box]}"
: >"$proxy_state_path"
tray_state proxy
expect "C6 空缓存 (确认都没跑) → 隐藏, 不回退 pgrep" "$_tv" "0"
expect "C6b 都没跑 → 无图标源覆盖" "$_ti" ""
# 无缓存 + pgrep 命中 → 回退旧行为
printf '#!/bin/sh\nexit 0\n' >"$TMPBIN/pgrep"
chmod +x "$TMPBIN/pgrep"
rm -f "$proxy_state_path"
tray_state proxy
expect "C7 无缓存 + pgrep 命中 → 可见" "$_tv" "1"
expect "C7b 回退探测 dae 优先 (同 module.sh)" "$_ti" "$TRAY_PROXY_ICON_DAE"
# 只有 sing-box 在跑 → 回退探测也要换图标
printf '#!/bin/sh\n[ "$2" = sing-box ]\n' >"$TMPBIN/pgrep"
chmod +x "$TMPBIN/pgrep"
tray_state proxy
expect "C8 回退探测仅 sing-box → sing-box 图标" "$_ti" "$TRAY_PROXY_ICON_SINGBOX"
expect "C8b 回退探测仅 sing-box → sing-box 菜单" "$_tm" "${TRAY_MENU[proxy:sing-box]}"
printf '#!/bin/sh\nexit 1\n' >"$TMPBIN/pgrep"
chmod +x "$TMPBIN/pgrep"
d1=$(tray_icon "$TRAY_PROXY_ICON_DAE" "$white")
d2=$(tray_icon "$TRAY_PROXY_ICON_SINGBOX" "$white")
# _ti 必须命中 prewarm 预热过的源: 否则运行时会现场渲染新文件, 正在 dock 的 GTK
# 拿不到图 (真实踩过: prewarm 用 raw:..., tick 用裸路径, 图标直接不显示)
printf 'dae=running\n' >"$proxy_state_path"
tray_state proxy
check "C10 dae 的图标源在 prewarm 列表里" '[[ " ${TRAY_ICON_VARIANTS[proxy]} " == *" $_ti "* ]]'
printf 'sing-box=running\n' >"$proxy_state_path"
tray_state proxy
check "C11 sing-box 的图标源在 prewarm 列表里" '[[ " ${TRAY_ICON_VARIANTS[proxy]} " == *" $_ti "* ]]'
check "C12 品牌源带 raw: 前缀 (保持原色)" '[[ $_ti == raw:* ]]'
check "C9 两个 daemon 渲染成不同图标" '[[ -n $d1 && -n $d2 && $d1 != $d2 ]]'

# ================= D. screencast =================
echo "D. screencast"
rm -f "$screencast_pid_path"
tray_state screencast
expect "D1 无 pid 文件 → 隐藏" "$_tv" "0"
sleep 30 &
live_pid=$!
printf '%s\n' "$live_pid" >"$screencast_pid_path"
tray_state screencast
expect "D2 pid 存活 → 可见" "$_tv" "1"
expect "D3 颜色红" "$_tc" "$red"
contains "D4 tooltip 带 pid" "$_tt" "$live_pid"
kill "$live_pid" 2>/dev/null
wait "$live_pid" 2>/dev/null
tray_state screencast
expect "D5 pid 消失 → 隐藏" "$_tv" "0"

# ================= E. mpd =================
echo "E. mpd"
rm -f "$mpd_status_path"
tray_state mpd
expect "E1 缓存缺失 → 隐藏" "$_tv" "0"
printf 'Song - Artist|playing\n' >"$mpd_status_path"
tray_state mpd
expect "E2 playing → 可见" "$_tv" "1"
expect "E3 playing 蓝色" "$_tc" "$blue"
expect "E4 playing tooltip" "$_tt" "Playing: Song - Artist"
printf 'Song - Artist|pause\n' >"$mpd_status_path"
tray_state mpd
expect "E5 pause → 白色" "$_tc" "$white"
contains "E6 菜单含音量+" "$_tm" "$ST_MPD 4"
contains "E7 菜单含音量-" "$_tm" "$ST_MPD 5"
contains "E8 菜单含 stop(2)" "$_tm" "$ST_MPD 2"
contains "E9 菜单含 rmpc(3)" "$_tm" "$ST_MPD 3"

# ================= F. docker =================
echo "F. docker"
rm -f "$docker_count_path"
tray_state docker
expect "F1 缓存缺失 → 隐藏" "$_tv" "0"
printf '3 5 0 0\n' >"$docker_count_path"
tray_state docker
expect "F2 有容器 → 可见" "$_tv" "1"
expect "F3 有容器蓝色" "$_tc" "$blue"
expect "F4 tooltip 计数" "$_tt" "Docker: 3/5 running"
printf '3 5 1 0\n' >"$docker_count_path"
tray_state docker
expect "F5 unhealthy → 红色" "$_tc" "$red"
contains "F6 tooltip 含 unhealthy" "$_tt" "1 unhealthy"
printf '0 5 0 2\n' >"$docker_count_path"
tray_state docker
expect "F7 restarting → 黄色" "$_tc" "$yellow"
contains "F8 tooltip 含 restarting" "$_tt" "2 restarting"
printf '0 0 0 0\n' >"$docker_count_path"
tray_state docker
expect "F9 无容器 → 白色可见" "$_tc" "$white"

# ================= G. spawn / tick / 推送 =================
echo "G. spawn/tick"
mkdir -p "$TRAY_FIFO_DIR" "$TRAY_CACHE_DIR"
rm -f "$YAD_LOG_DIR"/*.log "$YAD_LOG_DIR"/*.argv
for k in "${TRAY_KEYS[@]}"; do tray_spawn "$k"; done
sleep 0.2
argv=$(cat "$YAD_LOG_DIR/mail.argv" 2>/dev/null)
contains "G1 yad 带 --listen" "$argv" "--listen"
contains "G2 yad 带 --no-middle" "$argv" "--no-middle"
contains "G3 yad 带 --hidden" "$argv" "--hidden"
check "G4 每个 key 都有独立 yad 进程" '(( ${#TRAY_PID[@]} == ${#TRAY_KEYS[@]} ))'

# 全隐藏 → 首次 tick 推 visible:false
rm -f "$mail_unread_path" "$rss_unread_path" "$proxy_state_path" "$mpd_status_path" "$docker_count_path" "$screencast_pid_path"
tray_tick
check "G5 全隐藏时仍推送状态 (mail)" 'wait_log mail "visible:false"'
check "G6 不推 icon 当隐藏" '[[ $(log_of mail) != *"icon:"* ]]'

# mail=2 → 依次推 icon/tooltip/menu/visible:true
printf '2\n' >"$mail_unread_path"
tray_tick
check "G7 出现时推 tooltip" 'wait_log mail "tooltip:Mail: 2 unread"'
check "G8 出现时推 icon" 'wait_log mail "icon:"'
check "G9 出现时推 menu" 'wait_log mail "menu:"'
check "G10 出现时推 visible:true" 'wait_log mail "visible:true"'
order=$(grep -n . "$YAD_LOG_DIR/mail.log")
check "G11 visible 在 icon 之前 (yad 隐藏时丢弃 icon)" \
    '[[ $(log_of mail | grep -n "visible:true" | tail -1 | cut -d: -f1) -lt $(log_of mail | grep -n "icon:" | tail -1 | cut -d: -f1) ]]'

# 状态不变 → 不重推状态; 隐藏→显示后的第一个 tick 只补推一次 icon
# (yad 的 icon: 受 visible && embedded 守卫, 同批的 visible:true 握手未完时
#  icon: 被丢弃 → 停在 yad 应用图标/绿色爪印; 见 tray_tick)
sleep 0.1
n1=$(grep -c '^icon:' "$YAD_LOG_DIR/mail.log")
tray_tick
sleep 0.1
n2=$(grep -c '^icon:' "$YAD_LOG_DIR/mail.log")
expect "G12 显示后下一 tick 补推一次 icon" "$((n2 - n1))" "1"
check "G12b 补推行只含 icon (不重推 tooltip/visible)" \
    '[[ $(log_of mail | tail -1) == icon:* ]]'
before=$(log_of mail)
tray_tick
sleep 0.1
expect "G12c 补推之后不再重复" "$(log_of mail)" "$before"

# 归零 → 只推 visible:false
printf '0\n' >"$mail_unread_path"
tray_tick
check "G13 归零推 visible:false" 'wait_log mail "visible:false"'

# 子进程死亡 → 重生并重推
dead_pid=${TRAY_PID[mail]}
kill "$dead_pid" 2>/dev/null
wait "$dead_pid" 2>/dev/null
printf '7\n' >"$mail_unread_path"
tray_tick
sleep 0.2
check "G14 yad 死亡后重生" '[[ ${TRAY_PID[mail]} != "$dead_pid" ]]'
check "G15 重生当轮不推送 (yad 未 dock)" '[[ $(log_of mail) != *"Mail: 7 unread"* ]]'
tray_tick
sleep 0.2
check "G16 重生后下一轮重推状态" '[[ $(log_of mail) == *"Mail: 7 unread"* ]]'

# 清理: 所有 yad 退出 + fifo 删除
tray_cleanup
sleep 0.2
alive=0
for k in "${TRAY_KEYS[@]}"; do
    kill -0 "${TRAY_PID[$k]}" 2>/dev/null && alive=$((alive + 1))
done
expect "G18 清理后子进程全部退出" "$alive" "0"
check "G19 清理后 FIFO 删除" '[[ -z $(ls "$TRAY_FIFO_DIR"/*.fifo 2>/dev/null) ]]'

# 静态守卫: 写端必须常开 (EOF/阻塞), 锁 fd 传给子进程会永不释放
check "G20 FIFO 用 read-write 常开" 'grep -q "exec {fd}<>" "$REPO/dwm-tray.sh"'
check "G21 子进程关闭锁 fd 9" 'grep -q "9>&-" "$REPO/dwm-tray.sh"'
check "G22 flock 单实例守卫" 'grep -q "flock -n 9" "$REPO/dwm-tray.sh"'
check "G23 trap 清理" 'grep -q "trap tray_cleanup" "$REPO/dwm-tray.sh"'
check "G24 不靠 kill 切换显隐" '! grep -q "kill.*TRAY_PID.*visible" "$REPO/dwm-tray.sh"'
# 左键: 回归 —— 首版只推了 menu, 从没设 action/--command, 左键点了没反应
argv=$(cat "$YAD_LOG_DIR/mail.argv" 2>/dev/null)
contains "G25 yad 启动参数带 --command" "$argv" "--command"
contains "G26 左键转发 ST_MAIL 1" "$argv" "$ST_MAIL 1"
argv=$(cat "$YAD_LOG_DIR/docker.argv" 2>/dev/null)
contains "G27 docker 左键转发 ST_DOCKER 1" "$argv" "$ST_DOCKER 1"
# 每个图标独立 WM_CLASS, dwm 的 tray_order 才能逐个排名。
# exec -a 只改 argv[0], GTK 的 WM_CLASS 仍是 yad/Yad; 必须用 yad 的
# --name/--class 才会写进 WM_CLASS (dwm 优先读 res_name).
argv=$(cat "$YAD_LOG_DIR/mail.argv" 2>/dev/null)
contains "G28 yad 启动参数带 --name=dwm-tray-<key>" "$argv" "--name=dwm-tray-mail"
contains "G29 yad 启动参数带 --class=dwm-tray-<key>" "$argv" "--class=dwm-tray-mail"

# ================= H. 生命周期 =================
echo "H. TERM 退出"
rm -f "$YAD_LOG_DIR"/*.pid
env -u DWM_TRAY_NO_DAEMON TRAY_INTERVAL=0.2 TRAY_LOCK="$TMPD/term.lock" \
    TRAY_FIFO_DIR="$TMPD/term-fifo" bash "$REPO/dwm-tray.sh" &
term_pid=$!
for _ in {1..50}; do
    ls "$YAD_LOG_DIR"/*.pid >/dev/null 2>&1 && break
    sleep 0.1
done
kill -TERM "$term_pid" 2>/dev/null
for _ in {1..50}; do
    kill -0 "$term_pid" 2>/dev/null || break
    sleep 0.1
done
check "H1 TERM 后 daemon 退出" '! kill -0 "$term_pid" 2>/dev/null'
alive=0
for f in "$YAD_LOG_DIR"/*.pid; do
    [ -f "$f" ] || continue
    kill -0 "$(cat "$f")" 2>/dev/null && alive=$((alive + 1))
done
expect "H2 TERM 后子进程全部退出" "$alive" "0"
check "H3 trap 在 cleanup 后 exit" 'grep -q "tray_cleanup; exit 0" "$REPO/dwm-tray.sh"'

# ================= I. 交互 / 菜单配置 =================
echo "I. click/menu config"
cmd="$REPO/dwm-statuscmd.sh"
expect "I1 动作码与 dwm-statuscmd.sh 对齐 (1..5)" \
    "${TRAY_ACT[left]} ${TRAY_ACT[middle]} ${TRAY_ACT[right]} ${TRAY_ACT[scroll-up]} ${TRAY_ACT[scroll-down]}" "1 2 3 4 5"
expect "I2 菜单项格式: 标签!\"命令\" ST_ID 动作码" "${TRAY_MENU[mail]}" \
    "Open Thunderbird!\"$cmd\" $ST_MAIL 1|Aerc!\"$cmd\" $ST_MAIL 3"
expect "I3 mpd 菜单保持声明顺序" "${TRAY_MENU[mpd]}" \
    "Open MPD!\"$cmd\" $ST_MPD 1|Volume +!\"$cmd\" $ST_MPD 4|Volume -!\"$cmd\" $ST_MPD 5|Stop MPD!\"$cmd\" $ST_MPD 2|rmpc!\"$cmd\" $ST_MPD 3"
missing=""
for k in "${TRAY_KEYS[@]}"; do [ -n "${TRAY_MENU[$k]:-}" ] || missing+="$k "; done
expect "I4 每个 key 都有右键菜单" "$missing" ""
TRAY_MENU[probe]="keep"
out=$(tray_menu probe "X" bogus 2>&1)
rc=$?
expect "I5 未知动作: 返回 1" "$rc" "1"
contains "I5b stderr 指出动作名" "$out" 'unknown action "bogus"'
expect "I5c 失败不改写已有菜单" "${TRAY_MENU[probe]}" "keep"
check "I6 左键命令用具名动作 (不再是裸 1)" 'grep -q "TRAY_ACT\[left\]" "$REPO/dwm-tray.sh"'
check "I7 回调里不再内联菜单字符串" '! grep -qF "_tm=\"" "$REPO/dwm-tray.sh"'
check "I8 菜单由 tray_state 统一取自 TRAY_MENU" 'grep -qF "TRAY_MENU[\$1]" "$REPO/dwm-tray.sh"'
expect "I9 proxy 的 sing-box 菜单标签跟右键行为一致" "${TRAY_MENU[proxy:sing-box]}" \
    "Node selection!\"$cmd\" $ST_PROXY 1|Web UI!\"$cmd\" $ST_PROXY 3"
check "I10 proxy 按在跑的 daemon 切菜单" 'grep -qF "TRAY_MENU[proxy:sing-box]" "$REPO/dwm-tray.sh"'

printf '\n%d passed, %d failed\n' "$pass" "$fail"
((fail == 0))
