#!/usr/bin/env bash
# theme.sh set_fcitx5_theme 回归测试:
# 配置变更时经 D-Bus 让运行中的 fcitx5 重载 classicui, 不重启进程
# (fcitx5 -r 新旧实例交替会清空 XIM_SERVERS, 导致 st 无法输入)
# 运行: bash tests/theme-fcitx5_test.sh
SCRIPT="$(dirname "$(dirname "$(readlink -f "$0")")")/tools/theme.sh"

fail=0
check() { # desc cond
    if eval "$2"; then
        echo "PASS: $1"
    else
        echo "FAIL: $1"
        fail=1
    fi
}

REAL_HOME="$HOME"
T_HOME=$(mktemp -d)
export HOME="$T_HOME"
trap 'rm -rf "$T_HOME"; export HOME="$REAL_HOME"' EXIT
mkdir -p "$HOME/.config/dwm" "$HOME/.config/fcitx5/conf" "$T_HOME/bin"
T_BIN="$T_HOME/bin"
FCITX_LOG="$T_HOME/fcitx5.log"
BUSCTL_LOG="$T_HOME/busctl.log"

cat >"$T_BIN/fcitx5" <<EOF
#!/usr/bin/env bash
echo "\$*" >>"$FCITX_LOG"
exit 0
EOF
cat >"$T_BIN/busctl" <<EOF
#!/usr/bin/env bash
echo "\$*" >>"$BUSCTL_LOG"
exit "\${MOCK_BUSCTL_RC:-0}"
EOF
printf '#!/usr/bin/env bash\nexit 1\n' >"$T_BIN/pgrep"
printf '#!/usr/bin/env bash\nexit 0\n' >"$T_BIN/sleep"
chmod +x "$T_BIN/fcitx5" "$T_BIN/busctl" "$T_BIN/pgrep" "$T_BIN/sleep"
export PATH="$T_BIN:$PATH"

source "$SCRIPT"
system-notify() { :; }
info-notify() { :; }
tool-notify() { :; }

CONF="$HOME/.config/fcitx5/conf/classicui.conf"
printf '%s\n' '{"light":{"fcitx5":"default"},"dark":{"fcitx5":"default-dark"}}' >"$HOME/.config/dwm/theme.json"
printf '%s\n' 'Theme=Old' 'DarkTheme=OldDark' 'UseDarkTheme=False' >"$CONF"
reset_logs() { rm -f "$FCITX_LOG" "$BUSCTL_LOG"; }
expected_busctl="--user --auto-start=no call org.fcitx.Fcitx5 /controller org.fcitx.Fcitx.Controller1 ReloadAddonConfig s classicui"

# ---------- 场景 1: 配置变化 → 写文件并经 D-Bus 重载, 不启动/重启 fcitx5 ----------
reset_logs
set_fcitx5_theme
rc=$?
check "s1 返回成功" '[ "$rc" -eq 0 ]'
check "s1 写入 Theme" 'grep -qx "Theme=default" "$CONF"'
check "s1 写入 DarkTheme" 'grep -qx "DarkTheme=default-dark" "$CONF"'
check "s1 写入 UseDarkTheme" 'grep -qx "UseDarkTheme=True" "$CONF"'
check "s1 D-Bus 重载 classicui addon" 'grep -qxF -- "$expected_busctl" "$BUSCTL_LOG"'
check "s1 未调用 fcitx5 进程" '[ ! -s "$FCITX_LOG" ]'

# ---------- 场景 2: 配置已一致 → 幂等返回, 不再调用 busctl/fcitx5 ----------
reset_logs
set_fcitx5_theme
rc=$?
check "s2 幂等返回成功" '[ "$rc" -eq 0 ]'
check "s2 不调用 busctl" '[ ! -s "$BUSCTL_LOG" ]'
check "s2 不调用 fcitx5" '[ ! -s "$FCITX_LOG" ]'

# ---------- 场景 3: busctl 失败/服务未运行 → 吞错返回 0, 配置仍已写入, 不拉起 fcitx5 ----------
printf '%s\n' 'Theme=Old' 'DarkTheme=OldDark' 'UseDarkTheme=False' >"$CONF"
reset_logs
MOCK_BUSCTL_RC=1 set_fcitx5_theme
rc=$?
check "s3 busctl 失败仍返回成功" '[ "$rc" -eq 0 ]'
check "s3 配置已写入" 'grep -qx "Theme=default" "$CONF" && grep -qx "DarkTheme=default-dark" "$CONF" && grep -qx "UseDarkTheme=True" "$CONF"'
check "s3 仍尝试调用一次 busctl" '[ -s "$BUSCTL_LOG" ] && [ "$(wc -l <"$BUSCTL_LOG")" -eq 1 ]'
check "s3 不调用 fcitx5" '[ ! -s "$FCITX_LOG" ]'

[ "$fail" -eq 0 ] && echo "ALL PASS" || echo "SOME FAIL"
exit "$fail"
