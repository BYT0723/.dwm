#!/usr/bin/env bash
# autostart.sh application_launch 回归测试:
# 仅在 fcitx5 未运行时启动, 不对运行中实例执行 fcitx5 -r
# (新旧实例交替卸载 xim addon 会清空 XIM_SERVERS, 导致 st 无法输入)
# 运行: bash tests/autostart-fcitx5_test.sh

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AUTOSTART="$REPO/autostart.sh"
T_HOME=$(mktemp -d)
T_BIN="$T_HOME/bin"
export PATH="$T_BIN:$PATH"

fail=0
check() {
    if eval "$2"; then
        echo "PASS: $1"
    else
        echo "FAIL: $1"
        fail=1
    fi
}

cleanup() { rm -rf "$T_HOME"; }
trap cleanup EXIT
mkdir -p "$T_BIN"

PGREP_LOG="$T_HOME/pgrep.log"
FCITX_LOG="$T_HOME/fcitx5.log"
cat >"$T_BIN/pgrep" <<EOF
#!/usr/bin/env bash
echo "\$*" >>"$PGREP_LOG"
exit "\${MOCK_PGREP_RC:-1}"
EOF
cat >"$T_BIN/fcitx5" <<EOF
#!/usr/bin/env bash
echo "args:\$*" >>"$FCITX_LOG"
exit 0
EOF
chmod +x "$T_BIN/pgrep" "$T_BIN/fcitx5"

awk '/^application_launch\(\) \{/,/^\}/' "$AUTOSTART" >"$T_HOME/application_launch.sh"
check "提取 application_launch 函数" '[ -s "$T_HOME/application_launch.sh" ]'
source "$T_HOME/application_launch.sh"
launch() { :; }
CONKY_AUTOSTART=0
reset_logs() { rm -f "$PGREP_LOG" "$FCITX_LOG"; }

# ---------- 场景 1: fcitx5 未运行 → 启动一次且不带 -r ----------
reset_logs
MOCK_PGREP_RC=1 application_launch
wait
rc=$?
check "s1 返回成功" '[ "$rc" -eq 0 ]'
check "s1 检测 fcitx5 进程" 'grep -qx -- "-x fcitx5" "$PGREP_LOG"'
check "s1 未运行时启动 fcitx5 一次" '[ -f "$FCITX_LOG" ] && [ "$(wc -l <"$FCITX_LOG")" -eq 1 ]'
check "s1 启动不带 -r" 'grep -qx "args:" "$FCITX_LOG"'

# ---------- 场景 2: fcitx5 已在运行 → 不启动也不替换 ----------
reset_logs
MOCK_PGREP_RC=0 application_launch
wait
rc=$?
check "s2 返回成功" '[ "$rc" -eq 0 ]'
check "s2 检测 fcitx5 进程" 'grep -qx -- "-x fcitx5" "$PGREP_LOG"'
check "s2 运行中不调用 fcitx5" '[ ! -s "$FCITX_LOG" ]'

[ "$fail" -eq 0 ] && echo "ALL PASS" || echo "SOME FAIL"
exit "$fail"
