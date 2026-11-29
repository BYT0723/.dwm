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
last="${@: -1}"
out="${last#png:}"
printf 'PNG' >"$out"
EOF
cat >"$TMPBIN/fc-match" <<'EOF'
#!/bin/sh
echo "${MOCK_FONT:-/dev/null}"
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

# 测试用的字体文件 (存在即可, 内容无关)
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
: >"$MAGICK_COUNT"
: >"$ICON_CACHE_COUNT"
p=$(tray_icon "M" "$white")
icon_file="$TRAY_ICON_THEME_DIR/$TRAY_ICON_SUBDIR/$p.png"
check "A1 返回图标名 (无路径分隔符)" '[[ $p != */* ]]'
check "A2 PNG 落在 hicolor 主题里" '[[ -f $icon_file ]]'
n=$(wc -l <"$MAGICK_COUNT")
expect "A3 首次渲染调用 magick 一次" "$n" "1"
n=$(wc -l <"$ICON_CACHE_COUNT")
expect "A4 新图标刷新一次缓存" "$n" "1"
p2=$(tray_icon "M" "$white")
expect "A5 同参数命中缓存" "$p2" "$p"
n=$(wc -l <"$MAGICK_COUNT")
expect "A6 命中缓存不重复调用 magick" "$n" "1"
p3=$(tray_icon "M" "$yellow")
check "A7 换颜色生成不同图标" '[[ $p3 != "$p" ]]'
n=$(wc -l <"$MAGICK_COUNT")
expect "A8 新颜色重新渲染" "$n" "2"
TRAY_FONT="$TMPD/nope.ttf"
out=$(tray_icon "M" "$white" 2>/dev/null)
rc=$?
expect "A9 缺字体: 返回 1 且无输出" "$rc:$out" "1:"
export TRAY_FONT="$TMPD/font.ttf"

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
printf 'dae=suspended\n' >"$proxy_state_path"
tray_state proxy
expect "C4 dae suspended → 黄色" "$_tc" "$yellow"
printf 'sing-box=running\n' >"$proxy_state_path"
tray_state proxy
expect "C5 sing-box running → 可见" "$_tv" "1"
: >"$proxy_state_path"
tray_state proxy
expect "C6 空缓存 (确认都没跑) → 隐藏, 不回退 pgrep" "$_tv" "0"
# 无缓存 + pgrep 命中 → 回退旧行为
printf '#!/bin/sh\nexit 0\n' >"$TMPBIN/pgrep"
chmod +x "$TMPBIN/pgrep"
rm -f "$proxy_state_path"
tray_state proxy
expect "C7 无缓存 + pgrep 命中 → 可见" "$_tv" "1"
printf '#!/bin/sh\nexit 1\n' >"$TMPBIN/pgrep"
chmod +x "$TMPBIN/pgrep"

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

printf '\n%d passed, %d failed\n' "$pass" "$fail"
((fail == 0))
