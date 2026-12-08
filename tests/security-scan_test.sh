#!/usr/bin/env bash
# tools/security-scan.sh 回归测试
#   A. ClamAV 参数构造 / 静态守卫
#   B. SSH 权限审计
#   C. world-writable / SUID / capabilities
#   D. ClamAV 结果解析 (clean/found)
#   E. 缺病毒库跳过
#   F. 报告 / 状态 / latest / 轮转 / status
#   G. 单实例锁
#   H. 通知分级
#   I. systemd unit 静态守卫
#   J. install / uninstall
#
# 运行: bash tests/security-scan_test.sh

set -uo pipefail

DWM=${DWM:-"$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"}
TOOL="$DWM/tools/security-scan.sh"

pass=0
fail=0
ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$1"; }
no() { fail=$((fail + 1)); printf '  FAIL %s\n' "$1"; }
check() { if eval "$2"; then ok "$1"; else no "$1"; fi; }
risk_has() {
    local needle=$1 line
    for line in "${RISK_FINDINGS[@]}"; do
        [[ $line == *"$needle"* ]] && return 0
    done
    return 1
}

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP/home"
export XDG_CONFIG_HOME="$TMP/config"
export SECURITY_SCAN_STATE_DIR="$TMP/state"
export SECURITY_SCAN_DB_DIR="$TMP/db"
export SECURITY_SCAN_CLAMSCAN="$TMP/bin/clamscan"
export SECURITY_SCAN_GETCAP="$TMP/bin/getcap"
export SECURITY_SCAN_SYSTEMCTL="$TMP/bin/systemctl"
export CLAM_LOG="$TMP/clam.log"
export NOTIFY_LOG="$TMP/notify.log"
export SYSTEMCTL_LOG="$TMP/systemctl.log"
export PATH="$TMP/bin:$PATH"

mkdir -p "$HOME" "$TMP/bin" "$TMP/config" "$TMP/db"
: >"$TMP/db/main.cvd"

# ---------- mocks ----------
cat >"$TMP/bin/notify-send" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" >>"$NOTIFY_LOG"
EOF

cat >"$TMP/bin/clamscan" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" >>"$CLAM_LOG"
if [[ ${1:-} == --version ]]; then
    printf 'ClamAV 1.5.4/test\n'
    exit 0
fi
case ${CLAM_MODE:-clean} in
found)
    printf '%s/evil: Eicar-Test-Signature FOUND\n' "$HOME"
    printf '\n----------- SCAN SUMMARY -----------\n'
    printf 'Known viruses: 1\nEngine version: 1.5.4\nInfected files: 1\n'
    ;;
clean)
    printf '\n----------- SCAN SUMMARY -----------\n'
    printf 'Known viruses: 1\nEngine version: 1.5.4\nInfected files: 0\n'
    ;;
error)
    printf 'LibClamAV Error: boom\n' >&2
    exit 2
    ;;
esac
EOF

cat >"$TMP/bin/getcap" <<'EOF'
#!/usr/bin/env bash
[[ -n ${GETCAP_OUTPUT:-} ]] && printf '%s\n' "$GETCAP_OUTPUT"
exit 0
EOF

cat >"$TMP/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$SYSTEMCTL_LOG"
exit 0
EOF

chmod +x "$TMP/bin/notify-send" "$TMP/bin/clamscan" "$TMP/bin/getcap" "$TMP/bin/systemctl"

if [[ ! -f $TOOL ]]; then
    printf 'FAIL: missing %s\n' "$TOOL"
    exit 1
fi

# shellcheck source=../tools/security-scan.sh
source "$TOOL"

reset_env() {
    rm -rf "$TMP/state" "$HOME" "$TMP/config"
    mkdir -p "$TMP/state" "$HOME" "$TMP/config" "$TMP/db"
    : >"$TMP/db/main.cvd"
    : >"$CLAM_LOG" "$NOTIFY_LOG" "$SYSTEMCTL_LOG"
    SCAN_ROOT="$HOME"
    STATE_DIR="$TMP/state"
    DB_DIR="$TMP/db"
    KEEP=8
    export GETCAP_OUTPUT=
    unset CLAM_MODE
    RISK_FINDINGS=()
    for v in AUDIT_SSH AUDIT_WORLD AUDIT_SUID AUDIT_CAP; do
        printf -v "$v" 0
    done
}

printf '\nA. ClamAV 参数与静态守卫\n'
reset_env
CLAM_MODE=clean _run
check 'A1: 排除缓存目录' 'grep -qxF -- "--exclude-dir=/\\.cache(/|$)" "$CLAM_LOG"'
check 'A2: 排除 Steam' 'grep -qF -- "--exclude-dir=/\\.local/share/Steam(/|$)" "$CLAM_LOG"'
check 'A3: 排除 node_modules' 'grep -qF -- "--exclude-dir=/node_modules(/|$)" "$CLAM_LOG"'
check 'A4: 排除大镜像' 'grep -qF -- "--exclude=\\.(iso|img|qcow2|vdi|vmdk|vhd|vhdx|raw)$" "$CLAM_LOG"'
check 'A5: 不删除/移动/复制' '! grep -qE -- "^--(remove|move|copy)" "$CLAM_LOG"'
check 'A6: 递归 + infected + 不跨挂载点' 'grep -qx -- "-r" "$CLAM_LOG" && grep -qx -- "--infected" "$CLAM_LOG" && grep -qx -- "--cross-fs=no" "$CLAM_LOG"'

printf '\nB. SSH 权限审计\n'
reset_env
mkdir -p "$HOME/.ssh"
chmod 700 "$HOME/.ssh"
printf -- '-----BEGIN OPENSSH PRIVATE KEY-----\nx\n-----END OPENSSH PRIVATE KEY-----\n' >"$HOME/.ssh/id_ed25519"
chmod 600 "$HOME/.ssh/id_ed25519"
_audit_all
check 'B1: 700 目录 + 600 私钥不报风险' '[[ ${#RISK_FINDINGS[@]} -eq 0 ]]'
chmod 644 "$HOME/.ssh/id_ed25519"
_audit_all
check 'B2: 644 私钥被标记' '[[ ${#RISK_FINDINGS[@]} -gt 0 ]] && risk_has id_ed25519'
chmod 600 "$HOME/.ssh/id_ed25519"
chmod 755 "$HOME/.ssh"
_audit_all
check 'B3: 非 700 的 .ssh 目录被标记' 'risk_has ".ssh mode 755"'
check 'B4: 分类计数写入 AUDIT_SSH' '[[ $AUDIT_SSH -eq 1 ]]'

printf '\nC. world-writable / SUID / capabilities\n'
reset_env
touch "$HOME/ww"
chmod 666 "$HOME/ww"
_audit_all
check 'C1: 0666 文件被标记' 'risk_has "ww" && [[ $AUDIT_WORLD -eq 1 ]]'
reset_env
touch "$HOME/suid"
chmod 4755 "$HOME/suid"
_audit_all
check 'C2: SUID 文件被标记' 'risk_has "suid" && [[ $AUDIT_SUID -eq 1 ]]'
reset_env
export GETCAP_OUTPUT="$HOME/tool cap_net_raw=ep"
_audit_all
check 'C3: file capability 被标记' 'risk_has "cap_net_raw" && [[ $AUDIT_CAP -eq 1 ]]'
reset_env
_audit_all
check 'C4: 干净目录不报风险' '[[ ${#RISK_FINDINGS[@]} -eq 0 ]]'

printf '\nD. ClamAV 结果解析\n'
reset_env
CLAM_MODE=clean _run
check 'D1: clean → status=clean' 'grep -qx "status=clean" "$STATE_DIR/state"'
check 'D2: clean → infected=0' 'grep -qx "infected=0" "$STATE_DIR/state"'
reset_env
CLAM_MODE=found _run
check 'D3: found → status=findings' 'grep -qx "status=findings" "$STATE_DIR/state"'
check 'D4: found → infected=1' 'grep -qx "infected=1" "$STATE_DIR/state"'
check 'D5: 报告含 FOUND 行' 'grep -q "Eicar-Test-Signature FOUND" "$STATE_DIR/latest.log"'
reset_env
CLAM_MODE=error _run
check 'D6: clamscan 错误 → status=error' 'grep -qx "status=error" "$STATE_DIR/state"'

printf '\nE. 缺病毒库\n'
reset_env
mkdir -p "$TMP/nodb"
DB_DIR="$TMP/nodb"
: >"$CLAM_LOG"
CLAM_MODE=clean _run
check 'E1: 缺库不调用 clamscan' '[[ ! -s $CLAM_LOG ]]'
check 'E2: 缺库通知 critical 且给出 freshclam 命令' 'grep -qx critical "$NOTIFY_LOG" && grep -qi "clamav-freshclam" "$NOTIFY_LOG"'
check 'E3: 缺库状态为 error' 'grep -qx "status=error" "$STATE_DIR/state"'

printf '\nF. 报告 / 状态 / 轮转 / status\n'
reset_env
mkdir -p "$STATE_DIR/reports"
i=1
while ((i <= 9)); do
    printf 'old\n' >"$STATE_DIR/reports/scan-2020010${i}-000000.log"
    i=$((i + 1))
done
CLAM_MODE=clean _run
check 'F1: 报告写入 reports/' 'ls "$STATE_DIR"/reports/scan-*.log >/dev/null 2>&1'
check 'F2: latest.log 指向最新报告' '[[ -L $STATE_DIR/latest.log && -e $STATE_DIR/latest.log ]]'
check 'F3: 只保留 8 份报告' '[[ $(find "$STATE_DIR/reports" -maxdepth 1 -name "scan-*.log" | wc -l) -eq 8 ]]'
check 'F4: 状态含 report 路径' 'grep -q "^report=$STATE_DIR/reports/scan-" "$STATE_DIR/state"'
check 'F5: status 可读' '_status >"$TMP/status.out" 2>/dev/null; grep -qx "status=clean" "$TMP/status.out"'

printf '\nG. 单实例锁\n'
reset_env
mkdir -p "$STATE_DIR"
flock "$STATE_DIR/lock" sleep 3 &
lock_pid=$!
sleep 0.3
: >"$CLAM_LOG"
CLAM_MODE=clean _run
check 'G1: 锁被占用时不启动 clamscan' '[[ ! -s $CLAM_LOG ]]'
wait "$lock_pid" 2>/dev/null || true

printf '\nH. 通知分级\n'
reset_env
CLAM_MODE=clean _run
check 'H1: 干净结果 normal 且进 history (无 history-ignore)' 'grep -qx normal "$NOTIFY_LOG" && ! grep -qx history-ignore "$NOTIFY_LOG"'
reset_env
CLAM_MODE=found _run
check 'H2: 有发现 critical' 'grep -qx critical "$NOTIFY_LOG"'

printf '\nI. systemd unit 静态守卫\n'
unit_dir="$DWM/systemd/user"
check 'I1: service 文件存在' '[[ -f $unit_dir/dwm-security-scan.service ]]'
check 'I2: timer 文件存在' '[[ -f $unit_dir/dwm-security-scan.timer ]]'
check 'I3: ExecStart 指向 security-scan.sh run' 'grep -qx "ExecStart=%h/.dwm/tools/security-scan.sh run" "$unit_dir/dwm-security-scan.service"'
check 'I4: Nice=19' 'grep -qx "Nice=19" "$unit_dir/dwm-security-scan.service"'
check 'I5: 周日 09:00' 'grep -qx "OnCalendar=Sun 09:00" "$unit_dir/dwm-security-scan.timer"'
check 'I6: Persistent=true (关机补跑)' 'grep -qx "Persistent=true" "$unit_dir/dwm-security-scan.timer"'
check 'I7: 随机延迟' 'grep -qx "RandomizedDelaySec=30m" "$unit_dir/dwm-security-scan.timer"'

printf '\nJ. install / uninstall\n'
reset_env
: >"$SYSTEMCTL_LOG"
_install
reject_rc=$?
check 'J1: 非 ~/.dwm 仓库拒绝安装' '[[ $reject_rc -ne 0 && ! -s $SYSTEMCTL_LOG ]]'
reset_env
fake_dwm="$HOME/.dwm"
mkdir -p "$fake_dwm/systemd/user" "$TMP/nodb-j"
DB_DIR="$TMP/nodb-j"
cp "$DWM/systemd/user/dwm-security-scan.service" "$DWM/systemd/user/dwm-security-scan.timer" "$fake_dwm/systemd/user/"
DWM_DIR="$fake_dwm"
: >"$SYSTEMCTL_LOG"
_install
install_rc=$?
check 'J2: 规范路径安装成功' '[[ $install_rc -eq 0 ]]'
check 'J3: unit 软链到 user config' '[[ -L $XDG_CONFIG_HOME/systemd/user/dwm-security-scan.timer && -L $XDG_CONFIG_HOME/systemd/user/dwm-security-scan.service ]]'
check 'J4: enable timer' 'grep -qx -- "--user enable --now dwm-security-scan.timer" "$SYSTEMCTL_LOG"'
check 'J5: 缺库时启用 clamav-freshclam' 'grep -qx -- "enable --now clamav-freshclam.service" "$SYSTEMCTL_LOG"'
: >"$SYSTEMCTL_LOG"
_uninstall
check 'J6: uninstall 停用 timer' 'grep -qx -- "--user disable --now dwm-security-scan.timer" "$SYSTEMCTL_LOG"'
check 'J7: uninstall 删除软链' '[[ ! -e $XDG_CONFIG_HOME/systemd/user/dwm-security-scan.timer ]]'

printf '\n----------------------------------------\n'
printf 'PASS: %d  FAIL: %d\n' "$pass" "$fail"
[[ $fail -eq 0 ]]
