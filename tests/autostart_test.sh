#!/usr/bin/env bash
# utils/launch.sh launch() 重入/竞态回归测试 (供 autostart.sh 与 tools/theme.sh 共用):
#   A. 并发重入: 多个实例同时 launch check 同一 name, 只允许一个实例启动
#   B. restart: 旧进程退出后新进程才启动 (新旧不并存), 且 pid 文件更新
#   C. 锁不被长驻后台进程继承: 进程存活期间锁须已释放 (否则后续 launch 永远拿不到锁)
#   D. 死 pid 文件: 记录已死进程时 check 应重新启动
# 运行: bash tests/autostart_test.sh

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LAUNCH_LIB="$REPO/utils/launch.sh"
TEST_DIR=$(mktemp -d)
BIN="$TEST_DIR/bin"
mkdir -p "$BIN"
export PATH="$BIN:$PATH"

# launch() 已抽到 utils/launch.sh, 文件只含函数定义, 可直接 source
if ! grep -q '^launch() {' "$LAUNCH_LIB"; then
    echo "FAIL: cannot find launch() in $LAUNCH_LIB"
    exit 1
fi

NAME="autostart-test-$$"
PF="/tmp/dwm-status/autostart-launch-$NAME.pid"
LF="/tmp/dwm-status/autostart-launch-$NAME.lock"
MARKER="$TEST_DIR/marker"

cleanup() {
    rm -f "$PF" "$LF"
    # 清理测试遗留进程
    local pid
    [ -f "$PF" ] && pid=$(cat "$PF") && kill "$pid" 2>/dev/null
    rm -rf "$TEST_DIR"
}
trap cleanup EXIT

fail=0
check() { # $1=用例名 $2=断言表达式 (eval 后 0 为通过)
    if eval "$2" >/dev/null 2>&1; then
        echo "PASS: $1"
    else
        echo "FAIL: $1"
        fail=1
    fi
}

# 每次测试独立进程数
marker_sleep() { echo $$ >>"$MARKER"; sleep 1; }

# 长驻进程 (写标记 + 不退出, 由 restart 杀掉)
daemon_cmd() { echo $$ >>"$MARKER"; while :; do sleep 60; done; }

source "$LAUNCH_LIB"

# ---- A. 并发重入互斥 ----
for round in 1 2 3 4 5; do
    : >"$MARKER"
    rm -f "$PF" "$LF"
    for _ in $(seq 1 12); do
        launch check "$NAME" marker_sleep &
    done
    wait
    sleep 1.2 # 等 marker_sleep 全部退出, 避免与下一轮混淆
    n=$(wc -l <"$MARKER")
    check "A$round: 12 并发 check 只启动 1 个 (实际 $n)" "[ \"$n\" -eq 1 ]"
done

# ---- B. restart: 新旧不并存 + pid 文件更新 ----
: >"$MARKER"
rm -f "$PF" "$LF"
launch check "$NAME" daemon_cmd
old_pid=$(cat "$PF")
check "B: 首次 check 启动 daemon (pid=$old_pid)" 'kill -0 "$old_pid" 2>/dev/null'

sleep 0.3
launch restart "$NAME" daemon_cmd
new_pid=$(cat "$PF")
check "B: restart 后旧进程已退出 (pid=$old_pid)" '! kill -0 "$old_pid" 2>/dev/null'
check "B: 新进程存活且 pid 文件更新 (new=$new_pid)" '[ -n "$new_pid" ] && [ "$new_pid" != "$old_pid" ] && kill -0 "$new_pid" 2>/dev/null'

# ---- C. check 语义: 存活进程不重复启动 (锁可用性已由 B 的 restart 成功证明) ----
n0=$(wc -l <"$MARKER")
launch check "$NAME" marker_sleep
sleep 0.2
n1=$(wc -l <"$MARKER")
check "C: 存活进程不重复启动 (marker $n0 -> $n1)" "[ \"$n1\" -eq \"$n0\" ]"

# 清理 daemon
launch restart "$NAME" true
sleep 0.2

# ---- D. 死 pid 文件: check 应重新启动 ----
: >"$MARKER"
echo 999999 >"$PF"
launch check "$NAME" marker_sleep
sleep 0.2
check "D: 死 pid 时 check 重新启动" 'kill -0 "$(cat "$PF")" 2>/dev/null'
check "D: pid 文件已更新为活进程" '[ "$(cat "$PF")" != "999999" ]'

# ---- E. restart 在无 pid 文件时正常工作 ----
rm -f "$PF"
launch restart "$NAME" marker_sleep
sleep 0.2
check "E: 无 pid 文件时 restart 直接启动" 'kill -0 "$(cat "$PF")" 2>/dev/null'

# ---- F. theme 切换 marker: 新鲜 marker 只重载状态栏, 过期 marker 走完整 autostart ----
# 用临时副本 + 精简 PATH (无 autorandr, 不碰真实桌面) 运行 autostart.sh
AUTO_DIR=$(mktemp -d)
AUTO_WORK="$AUTO_DIR/work"
AUTO_BIN="$AUTO_DIR/bin"
AUTO_LOG="$AUTO_DIR/log"
AUTO_MARK="$AUTO_DIR/theme-reload"
mkdir -p "$AUTO_WORK/tools" "$AUTO_WORK/utils" "$AUTO_BIN"
cp "$REPO/autostart.sh" "$AUTO_WORK/autostart.sh"
for cmd in bash dirname realpath find grep rm; do
    ln -s "$(command -v "$cmd")" "$AUTO_BIN/$cmd"
done
cat >"$AUTO_WORK/tools/keyboard.sh" <<'EOF'
#!/bin/bash
echo "keyboard $*" >>"$AUTO_LOG"
EOF
cat >"$AUTO_WORK/tools/wallpaper.sh" <<'EOF'
#!/bin/bash
echo "wallpaper $*" >>"$AUTO_LOG"
EOF
cat >"$AUTO_WORK/tools/steam-workshop-auto.sh" <<'EOF'
#!/bin/bash
echo "steam-workshop-auto $*" >>"$AUTO_LOG"
EOF
cat >"$AUTO_WORK/dwm-status.sh" <<'EOF'
#!/bin/bash
echo "dwm-status $*" >>"$AUTO_LOG"
EOF
cat >"$AUTO_WORK/dwm-launcher.sh" <<'EOF'
#!/bin/bash
echo "dwm-launcher $*" >>"$AUTO_LOG"
EOF
cat >"$AUTO_WORK/utils/launch.sh" <<'EOF'
launch() { echo "launch $*" >>"$AUTO_LOG"; }
EOF
cat >"$AUTO_BIN/fcitx5" <<'EOF'
#!/bin/bash
echo "fcitx5 $*" >>"$AUTO_LOG"
EOF
chmod +x "$AUTO_BIN/fcitx5"

# 新鲜 marker: 只跑 dwm-status.sh reboot 后退出, 不跑 autorandr/其他应用

: >"$AUTO_LOG"
touch "$AUTO_MARK"
PATH="$AUTO_BIN" THEME_RELOAD_MARKER="$AUTO_MARK" AUTO_LOG="$AUTO_LOG" \
    /bin/bash "$AUTO_WORK/autostart.sh"
rc=$?
check "F1 新鲜 marker: autostart 返回 0" "[ $rc -eq 0 ]"
check "F2 新鲜 marker: 只执行 dwm-status reboot" \
    "[ \"\$(cat \"$AUTO_LOG\")\" = 'dwm-status reboot' ]"
check "F3 新鲜 marker: 已消费删除" "[ ! -e \"$AUTO_MARK\" ]"

# 过期 marker (>1 分钟): 忽略并走完整 autostart
: >"$AUTO_LOG"
touch "$AUTO_MARK"
touch -d '2 minutes ago' "$AUTO_MARK"
PATH="$AUTO_BIN" THEME_RELOAD_MARKER="$AUTO_MARK" AUTO_LOG="$AUTO_LOG" \
    /bin/bash "$AUTO_WORK/autostart.sh"
rc=$?
/usr/bin/sleep 0.2
check "F4 过期 marker: 返回 0 且已清理" "[ $rc -eq 0 ] && [ ! -e \"$AUTO_MARK\" ]"
check "F5 过期 marker: 走完整 autostart (keyboard + launch + dwm-status)" \
    "grep -q '^keyboard set' \"$AUTO_LOG\" && grep -q '^launch check picom' \"$AUTO_LOG\" && grep -q '^dwm-status reboot$' \"$AUTO_LOG\""
rm -rf "$AUTO_DIR"

if [ "$fail" -eq 0 ]; then
    echo "ALL TESTS PASSED"
else
    echo "SOME TESTS FAILED"
    exit 1
fi