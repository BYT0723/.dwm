#!/usr/bin/env bash
# tools/security-scan.sh — 定期扫描 HOME 的病毒与风险
#
# Usage:
#   security-scan.sh run         # 立即扫描 (systemd oneshot 调用)
#   security-scan.sh status      # 查看上次结果
#   security-scan.sh install     # 安装 systemd user timer; 缺库时经 polkit 启用 freshclam
#   security-scan.sh uninstall   # 停用并移除 timer (保留报告/状态)
#
# Env (覆盖/测试用):
#   SECURITY_SCAN_ROOT       扫描根, 默认 $HOME
#   SECURITY_SCAN_STATE_DIR  状态/报告目录, 默认 $XDG_STATE_HOME/dwm/security-scan
#   SECURITY_SCAN_KEEP       保留报告份数, 默认 8
#   SECURITY_SCAN_CLAMSCAN   clamscan 路径, 默认 clamscan
#   SECURITY_SCAN_DB_DIR     病毒库目录, 默认 /var/lib/clamav
#   SECURITY_SCAN_GETCAP     getcap 路径
#   SECURITY_SCAN_SYSTEMCTL  systemctl 路径
#   SECURITY_SCAN_FIND       find 路径
#
# 依赖: bash, clamscan, find, stat, getcap, flock, systemd (user), utils/notify.sh

set -uo pipefail
umask 077

SELF=$(readlink -f "${BASH_SOURCE[0]}")
DWM_DIR=$(cd "$(dirname "$SELF")/.." && pwd)
# shellcheck source=../utils/notify.sh
source "$DWM_DIR/utils/notify.sh"

SCAN_ROOT=${SECURITY_SCAN_ROOT:-$HOME}
STATE_DIR=${SECURITY_SCAN_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/dwm/security-scan}
KEEP=${SECURITY_SCAN_KEEP:-8}
CLAMSCAN_CMD=${SECURITY_SCAN_CLAMSCAN:-clamscan}
DB_DIR=${SECURITY_SCAN_DB_DIR:-/var/lib/clamav}
GETCAP_CMD=${SECURITY_SCAN_GETCAP:-getcap}
SYSTEMCTL_CMD=${SECURITY_SCAN_SYSTEMCTL:-systemctl}
FIND_CMD=${SECURITY_SCAN_FIND:-find}

# ClamAV 排除目录 (正则, 匹配完整路径). 缓存/游戏/依赖/沙箱不扫.
EXCLUDE_DIRS=(
    '/\.cache(/|$)'
    '/\.local/share/Trash(/|$)'
    '/\.local/share/Steam(/|$)'
    '/\.steam(/|$)'
    '/SteamLibrary(/|$)'
    '/steamapps(/|$)'
    '/\.git(/|$)'
    '/\.hg(/|$)'
    '/\.svn(/|$)'
    '/node_modules(/|$)'
    '/\.cargo/registry(/|$)'
    '/\.rustup(/|$)'
    '/\.npm(/|$)'
    '/\.pnpm-store(/|$)'
    '/go/pkg/mod(/|$)'
    '/\.gradle(/|$)'
    '/\.m2(/|$)'
    '/(\.venv|venv)(/|$)'
    '/__pycache__(/|$)'
    '/\.docker(/|$)'
    '/\.local/share/containers(/|$)'
    '/snap(/|$)'
    '/\.var/app(/|$)'
)
EXCLUDE_FILES='\.(iso|img|qcow2|vdi|vmdk|vhd|vhdx|raw)$'

RISK_FINDINGS=()
AUDIT_SSH=0
AUDIT_WORLD=0
AUDIT_SUID=0
AUDIT_CAP=0

_state_init() {
    mkdir -p "$STATE_DIR/reports" 2>/dev/null
}

_db_ok() {
    local f
    for f in "$DB_DIR"/*.cvd "$DB_DIR"/*.cld; do
        [[ -f $f ]] && return 0
    done
    return 1
}

_db_summary() {
    local f
    f=$(ls -1t "$DB_DIR"/*.cvd "$DB_DIR"/*.cld 2>/dev/null | head -n 1)
    if [[ -n $f ]]; then
        printf '%s (%s)' "${f##*/}" "$(date -r "$f" +%F 2>/dev/null || printf '?')"
    else
        printf 'unavailable'
    fi
}

# find + 与 ClamAV 一致的 prune (缓存/游戏/依赖/沙箱), 其余参数透传.
_find_pruned() {
    local root=$SCAN_ROOT
    local -a prune=(
        -path "$root/.cache" -o
        -path "$root/.local/share/Trash" -o
        -path "$root/.local/share/Steam" -o
        -path "$root/.steam" -o
        -path "$root/SteamLibrary" -o
        -path "$root/.cargo/registry" -o
        -path "$root/.rustup" -o
        -path "$root/.npm" -o
        -path "$root/.pnpm-store" -o
        -path "$root/go/pkg/mod" -o
        -path "$root/.gradle" -o
        -path "$root/.m2" -o
        -path "$root/.docker" -o
        -path "$root/.local/share/containers" -o
        -path "$root/snap" -o
        -path "$root/.var/app" -o
        -name node_modules -o
        -name .git -o
        -name .hg -o
        -name .svn -o
        -name venv -o
        -name .venv -o
        -name __pycache__ -o
        -name '*.iso' -o
        -name '*.img' -o
        -name '*.qcow2' -o
        -name '*.vdi' -o
        -name '*.vmdk' -o
        -name '*.vhd' -o
        -name '*.vhdx' -o
        -name '*.raw'
    )
    "$FIND_CMD" "$root" -xdev \( "${prune[@]}" \) -prune -o "$@" -print 2>/dev/null
}

_audit_ssh() {
    local ssh="$SCAN_ROOT/.ssh" mode f m base
    [[ -d $ssh ]] || return 0

    mode=$(stat -c '%a' "$ssh" 2>/dev/null) || mode=""
    if [[ $mode =~ ^[0-7]+$ ]] && (((8#$mode & 077) != 0)); then
        RISK_FINDINGS+=("[ssh] $ssh mode $mode (expected 700)")
    fi

    while IFS= read -r -d '' f; do
        base=${f##*/}
        if [[ $base == id_* && $base != *.pub ]] || grep -qE 'BEGIN .*PRIVATE KEY' "$f" 2>/dev/null; then
            m=$(stat -c '%a' "$f" 2>/dev/null) || continue
            if [[ $m =~ ^[0-7]+$ ]] && (((8#$m & 077) != 0)); then
                RISK_FINDINGS+=("[ssh] $f mode $m (expected 600)")
            fi
        fi
    done < <("$FIND_CMD" "$ssh" -maxdepth 1 -type f -print0 2>/dev/null)
}

_audit_world_writable() {
    local root=$SCAN_ROOT f mode
    mode=$(stat -c '%a' "$root" 2>/dev/null) || mode=""
    if [[ $mode =~ ^[0-7]+$ ]] && (((8#$mode & 002) != 0)); then
        RISK_FINDINGS+=("[home] $root mode $mode is world-writable")
    fi

    while IFS= read -r f; do
        [[ -n $f ]] && RISK_FINDINGS+=("[world-writable] $f")
    done < <(_find_pruned \( -type f -o -type d \) -perm -0002)
}

_audit_suid() {
    local f
    while IFS= read -r f; do
        [[ -n $f ]] && RISK_FINDINGS+=("[suid] $f")
    done < <(_find_pruned -type f -perm /6000)
}

_audit_caps() {
    command -v "$GETCAP_CMD" >/dev/null 2>&1 || return 0
    local out line
    out=$("$GETCAP_CMD" -r "$SCAN_ROOT" 2>/dev/null) || out=""
    while IFS= read -r line; do
        [[ -n $line ]] && RISK_FINDINGS+=("[capabilities] $line")
    done <<<"$out"
}

_audit_all() {
    local before
    RISK_FINDINGS=()

    before=0
    _audit_ssh
    AUDIT_SSH=$((${#RISK_FINDINGS[@]} - before))

    before=${#RISK_FINDINGS[@]}
    _audit_world_writable
    AUDIT_WORLD=$((${#RISK_FINDINGS[@]} - before))

    before=${#RISK_FINDINGS[@]}
    _audit_suid
    AUDIT_SUID=$((${#RISK_FINDINGS[@]} - before))

    before=${#RISK_FINDINGS[@]}
    _audit_caps
    AUDIT_CAP=$((${#RISK_FINDINGS[@]} - before))
}

_write_state() {
    local status=$1 infected=$2 risks=$3 report=$4
    {
        printf 'last_run=%s\n' "$(date -Is)"
        printf 'status=%s\n' "$status"
        printf 'infected=%s\n' "$infected"
        printf 'findings=%s\n' "$risks"
        printf 'report=%s\n' "$report"
    } >"$STATE_DIR/state.tmp.$$" && mv -f "$STATE_DIR/state.tmp.$$" "$STATE_DIR/state"
}

_rotate_reports() {
    local -a files
    mapfile -t files < <(ls -1t "$STATE_DIR"/reports/scan-*.log 2>/dev/null)
    local i
    for ((i = KEEP; i < ${#files[@]}; i++)); do
        rm -f -- "${files[i]}"
    done
}

_notify_result() {
    local status=$1 infected=$2 risks=$3 report=$4
    if [[ $status == error ]]; then
        system-notify critical "Home scan failed" "See report: $report"
    elif [[ $status == findings ]]; then
        system-notify critical "Home scan: $infected malware, $risks risk" "Report: $report"
    else
        system-notify normal "Home scan clean" "Report: $report"
    fi
}

_run() {
    _state_init || {
        printf 'security-scan: cannot create %s\n' "$STATE_DIR" >&2
        return 1
    }

    exec 9>"$STATE_DIR/lock" || return 1
    if ! flock -n 9; then
        exec 9>&-
        printf 'security-scan: another scan is running\n' >&2
        return 0
    fi

    if ! command -v "$CLAMSCAN_CMD" >/dev/null 2>&1; then
        system-notify critical "Home scan skipped" "clamscan not found."
        _write_state error 0 0 ""
        exec 9>&-
        return 0
    fi

    if ! _db_ok; then
        system-notify critical "Home scan skipped" \
            "ClamAV database not found in $DB_DIR. Run: systemctl enable --now clamav-freshclam.service (polkit) or sudo freshclam."
        _write_state error 0 0 ""
        exec 9>&-
        return 0
    fi

    local ts report tmp rc=0 infected=0 risks=0 status
    ts=$(date +%Y%m%d-%H%M%S)
    report="$STATE_DIR/reports/scan-$ts.log"
    tmp="$STATE_DIR/reports/.scan-$ts.$$.tmp"

    {
        printf '=== dwm security scan ===\n'
        printf 'started: %s\n' "$(date -Is)"
        printf 'host: %s\n' "$(uname -n)"
        printf 'root: %s\n' "$SCAN_ROOT"
        printf 'clamav: %s\n' "$("$CLAMSCAN_CMD" --version 2>/dev/null | head -n 1)"
        printf 'database: %s\n' "$(_db_summary)"
        printf 'excludes: %s\n' "$(IFS=' '; printf '%s' "${EXCLUDE_DIRS[*]}")"
        printf '\n--- malware ---\n'
    } >"$tmp" || {
        printf 'security-scan: cannot write %s\n' "$tmp" >&2
        exec 9>&-
        return 1
    }

    local -a args=("$CLAMSCAN_CMD" -r --infected --cross-fs=no)
    local d
    for d in "${EXCLUDE_DIRS[@]}"; do
        args+=(--exclude-dir="$d")
    done
    args+=(--exclude="$EXCLUDE_FILES" "$SCAN_ROOT")

    if command -v nice >/dev/null 2>&1 && command -v ionice >/dev/null 2>&1; then
        nice -n 19 ionice -c 3 "${args[@]}" >>"$tmp" 2>&1 || rc=$?
    elif command -v nice >/dev/null 2>&1; then
        nice -n 19 "${args[@]}" >>"$tmp" 2>&1 || rc=$?
    else
        "${args[@]}" >>"$tmp" 2>&1 || rc=$?
    fi

    infected=$(awk -F': *' '/^Infected files:/{v=$2} END{print v+0}' "$tmp")

    _audit_all
    risks=${#RISK_FINDINGS[@]}

    {
        printf '\n--- risk audit ---\n'
        printf 'ssh perms: %s\n' "$([[ $AUDIT_SSH -eq 0 ]] && printf OK || printf '%d issue(s)' "$AUDIT_SSH")"
        printf 'world-writable: %s\n' "$([[ $AUDIT_WORLD -eq 0 ]] && printf OK || printf '%d issue(s)' "$AUDIT_WORLD")"
        printf 'suid/sgid: %s\n' "$([[ $AUDIT_SUID -eq 0 ]] && printf OK || printf '%d issue(s)' "$AUDIT_SUID")"
        printf 'capabilities: %s\n' "$([[ $AUDIT_CAP -eq 0 ]] && printf OK || printf '%d issue(s)' "$AUDIT_CAP")"
        if ((risks > 0)); then
            printf '\n--- findings ---\n'
            printf '%s\n' "${RISK_FINDINGS[@]}"
        fi
    } >>"$tmp"

    status=clean
    if ((rc == 1 || infected > 0 || risks > 0)); then
        status=findings
    elif ((rc != 0)); then
        status=error
    fi

    {
        printf '\n--- result ---\n'
        if [[ $status == clean ]]; then
            printf 'clean\n'
        else
            printf '%s (malware: %d, risk: %d)\n' "$status" "$infected" "$risks"
        fi
    } >>"$tmp"

    mv -f "$tmp" "$report"
    ln -sfn "reports/${report##*/}" "$STATE_DIR/latest.log"

    _write_state "$status" "$infected" "$risks" "$report"
    _rotate_reports
    _notify_result "$status" "$infected" "$risks" "$report"

    exec 9>&-
    return 0
}

_status() {
    if [[ ! -f $STATE_DIR/state ]]; then
        printf 'security-scan: no scan yet\n'
        return 1
    fi
    cat "$STATE_DIR/state"
    [[ -e $STATE_DIR/latest.log ]] && printf 'latest=%s\n' "$STATE_DIR/latest.log"
    return 0
}

_install() {
    local udir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
    local src="$DWM_DIR/systemd/user"
    local want

    want=$(readlink -f "$HOME/.dwm" 2>/dev/null || true)
    if [[ $(readlink -f "$DWM_DIR") != "$want" ]]; then
        printf 'security-scan: run install from ~/.dwm (repo is %s)\n' "$DWM_DIR" >&2
        return 1
    fi

    if [[ ! -f $src/dwm-security-scan.service || ! -f $src/dwm-security-scan.timer ]]; then
        printf 'security-scan: missing unit files in %s\n' "$src" >&2
        return 1
    fi

    mkdir -p "$udir" || return 1
    ln -sfn "$src/dwm-security-scan.service" "$udir/dwm-security-scan.service"
    ln -sfn "$src/dwm-security-scan.timer" "$udir/dwm-security-scan.timer"

    "$SYSTEMCTL_CMD" --user daemon-reload
    if ! "$SYSTEMCTL_CMD" --user enable --now dwm-security-scan.timer; then
        printf 'security-scan: failed to enable dwm-security-scan.timer\n' >&2
        return 1
    fi

    if ! _db_ok; then
        printf 'security-scan: ClamAV database missing; enabling clamav-freshclam (polkit prompt)\n'
        "$SYSTEMCTL_CMD" enable --now clamav-freshclam.service ||
            printf 'security-scan: failed; run: sudo systemctl enable --now clamav-freshclam\n' >&2
    fi

    printf 'security-scan: timer installed (Sun 09:00, persistent). First scan skips until DB is ready.\n'
    return 0
}

_uninstall() {
    local udir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
    "$SYSTEMCTL_CMD" --user disable --now dwm-security-scan.timer >/dev/null 2>&1 || true
    rm -f "$udir/dwm-security-scan.service" "$udir/dwm-security-scan.timer"
    "$SYSTEMCTL_CMD" --user daemon-reload >/dev/null 2>&1 || true
    printf 'security-scan: timer removed (reports kept in %s)\n' "$STATE_DIR"
    return 0
}

# 直接执行才分发; 被 source (测试) 时只加载函数.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    case "${1:-}" in
    run) _run ;;
    status) _status ;;
    install) _install ;;
    uninstall) _uninstall ;;
    *)
        printf 'Usage: %s run|status|install|uninstall\n' "${0##*/}" >&2
        exit 2
        ;;
    esac
fi
