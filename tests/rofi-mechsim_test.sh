#!/usr/bin/env bash
# rofi/scripts/mechsim.sh 回归测试:
#   A. 注册表: 5 个入口 (toggle/volume/select-pack/install/remove)
#   B. toggle: 成功/失败通知
#   C. volume: yad 滑块确认后单次写入、取消/同值不写、校验与失败通知
#   D. select-pack: 解析 packs 选中星号、切换、当前项/取消/空列表/失败
#   E. install: mechvibes://install/ 链接下载/本地 yazi/yad zip 选择、取消/失败/缺工具
#   F. remove: 选择 + 确认 + pkexec、取消/失败
#
# 运行: bash tests/rofi-mechsim_test.sh

set -uo pipefail

DWM="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$DWM/rofi/scripts/mechsim.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

HOME="$TMP/home"
mkdir -p "$HOME/Downloads"
export HOME
export XDG_CONFIG_HOME="$HOME/.config"

LOG="$TMP/log"
CALL_LOG="$TMP/calls.log"
NOTIFY_LOG="$TMP/notify.log"
PACKS_FILE="$TMP/packs.txt"
SUB_FILE="$TMP/sub.txt"
INPUT_FILE="$TMP/input.txt"
LINK_FILE="$TMP/link.txt"
DBUS_LOG="$TMP/dbus.log"
export LOG CALL_LOG NOTIFY_LOG PACKS_FILE SUB_FILE INPUT_FILE LINK_FILE DBUS_LOG DBUS_SESSION_BUS_ADDRESS=test-session-bus

MOCK_MECHSIM="$TMP/bin/mechsim"
MOCK_PKEXEC="$TMP/bin/pkexec"
MOCK_TERM="$TMP/bin/term"
MOCK_YAZI="$TMP/bin/yazi"
MOCK_YAD="$TMP/bin/yad"
MOCK_CURL="$TMP/bin/curl"
MOCK_PICK="$TMP/pack.zip"
export MOCK_PICK
mkdir -p "$TMP/bin"

cat > "$MOCK_MECHSIM" <<'EOF'
#!/usr/bin/env bash
printf 'mechsim:%s\n' "$*" >> "$LOG"
cmd="${1:-}"
shift || true
case "$cmd" in
toggle)
    if [[ "${MOCK_FAIL:-}" == toggle ]]; then echo "toggle failed" >&2; exit 1; fi
    ;;
vol)
    if [[ $# -eq 0 ]]; then echo "${MOCK_VOL_LINE:-volume: ${MOCK_VOL:-50}%}"; exit 0; fi
    printf 'dbus=%s\n' "${DBUS_SESSION_BUS_ADDRESS:-unset}" >> "$DBUS_LOG"
    if [[ ! "$1" =~ ^[0-9]+$ ]] || (( 10#$1 > 100 )); then
        echo "mechsim: volume must be 0-100" >&2
        exit 2
    fi
    if [[ "${MOCK_FAIL:-}" == vol ]]; then echo "volume write failed" >&2; exit 1; fi
    echo "volume -> $1%"
    ;;
pack)
    if [[ $# -eq 0 ]]; then
        echo "current: ${MOCK_CURRENT:-pack-one (fr4)}"
        echo "usage: mechsim pack NAME"
        exit 0
    fi
    if [[ "${MOCK_FAIL:-}" == pack ]]; then echo "pack switch failed" >&2; exit 1; fi
    echo "switched to $1"
    ;;
packs)
    cat "$PACKS_FILE"
    ;;
install)
    if [[ "${MOCK_FAIL:-}" == install ]]; then echo "install failed: bad zip" >&2; exit 1; fi
    echo "installed from $1"
    ;;
remove)
    if [[ "${MOCK_FAIL:-}" == remove ]]; then echo "remove failed" >&2; exit 1; fi
    echo "removed '$1' from /tmp"
    ;;
esac
EOF

cat > "$MOCK_PKEXEC" <<'EOF'
#!/usr/bin/env bash
printf 'pkexec:%s\n' "$*" >> "$LOG"
if [[ "${MOCK_FAIL:-}" == pkexec ]]; then
    echo "Error executing command as another user: Not authorized" >&2
    exit 126
fi
exec "$@"
EOF

cat > "$MOCK_TERM" <<'EOF'
#!/usr/bin/env bash
printf 'term:%s\n' "$*" >> "$LOG"
exec "$@"
EOF

cat > "$MOCK_YAZI" <<'EOF'
#!/usr/bin/env bash
printf 'yazi:%s\n' "$*" >> "$LOG"
chooser=""
for arg in "$@"; do
    case "$arg" in --chooser-file=*) chooser="${arg#--chooser-file=}" ;; esac
done
if [[ -n "$chooser" && -n "${MOCK_PICK:-}" ]]; then
    printf '%s' "$MOCK_PICK" > "$chooser"
fi
EOF

cat > "$MOCK_YAD" <<'EOF'
#!/usr/bin/env bash
printf 'yad:%s\n' "$*" >> "$LOG"
if [[ " $* " == *" --scale "* ]]; then
    printf '%s\n' "${MOCK_YAD_VALUE:-70}"
    exit "${MOCK_YAD_STATUS:-0}"
fi
[[ -n "${MOCK_PICK:-}" ]] && printf '%s\n' "$MOCK_PICK"
EOF

cat > "$MOCK_CURL" <<'EOF'
#!/usr/bin/env bash
printf 'curl:%s\n' "$*" >> "$LOG"
out=""
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
    if [[ "${args[$i]}" == "-o" ]]; then out="${args[$((i + 1))]}"; fi
done
printf 'curl-out:%s\n' "$out" >> "$LOG"
if [[ -n "${MOCK_CURL_FAIL:-}" ]]; then
    echo "curl: (22) The requested URL returned error: 404" >&2
    exit 22
fi
cp "$MOCK_CURL_SRC" "$out"
EOF

chmod +x "$MOCK_MECHSIM" "$MOCK_PKEXEC" "$MOCK_TERM" "$MOCK_YAZI" "$MOCK_YAD" "$MOCK_CURL"

export MECHSIM_CMD="$MOCK_MECHSIM"
export PKEXEC="$MOCK_PKEXEC"
export TERMINAL="$MOCK_TERM"
export YAZI_CMD="$MOCK_YAZI"
export YAD="$MOCK_YAD"
export CURL_CMD="$MOCK_CURL"

fail=0
pass=0
ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$1"; }
no() { fail=$((fail + 1)); printf '  FAIL %s\n' "$1"; }
check() { if eval "$2"; then ok "$1"; else no "$1"; fi; }

reset() {
    : > "$LOG"
    : > "$CALL_LOG"
    : > "$NOTIFY_LOG"
    : > "$SUB_FILE"
    : > "$INPUT_FILE"
    : > "$LINK_FILE"
    : > "$DBUS_LOG"
    printf '  * pack-one (fr4)\n    pack two (blue)\n' > "$PACKS_FILE"
    unset MOCK_FAIL MOCK_SUB_CANCEL MOCK_LINK_CANCEL MOCK_NAME_CANCEL MOCK_CONFIRM
    unset MOCK_YAD_VALUE MOCK_YAD_STATUS MOCK_VOL_LINE MOCK_CURL_FAIL MOCK_CURL_SRC
}

run() {
    MECHSIM_NO_DISPATCH=1 bash -c '
        source "$0" >/dev/null 2>&1 || exit 99
        system-notify() { printf "system|%s|%s|%s\n" "$1" "$2" "$3" >> "$NOTIFY_LOG"; }
        info-notify() { printf "info|%s|%s|%s\n" "$1" "$2" "$3" >> "$NOTIFY_LOG"; }
        module_sub_rofi() {
            printf "sub|%s|%s\n" "$1" "$2" >> "$CALL_LOG"
            [[ -n "${MOCK_SUB_CANCEL:-}" ]] && return 1
            cat "$SUB_FILE" 2>/dev/null
            return 0
        }
        module_input() {
            printf "input|%s|%s|%s\n" "$1" "$2" "${3:-}" >> "$CALL_LOG"
            case "$1" in
            "Install Pack")
                [[ -n "${MOCK_LINK_CANCEL:-}" ]] && return 1
                cat "$LINK_FILE" 2>/dev/null
                ;;
            "Pack Name")
                [[ -n "${MOCK_NAME_CANCEL:-}" ]] && return 1
                cat "$INPUT_FILE" 2>/dev/null
                ;;
            *)
                cat "$INPUT_FILE" 2>/dev/null
                ;;
            esac
            return 0
        }
        module_confirm() {
            printf "confirm|%s\n" "$1" >> "$CALL_LOG"
            [[ "${MOCK_CONFIRM:-Yes}" == "Yes" ]]
        }
        eval "$1"
    ' "$SCRIPT" "$1"
}

# ---------------- A: 注册表 ----------------

reset
out=$(run 'printf "%s\n" "${MODULE_KEYS[*]}"')
check "A1 五个入口按序注册" '[[ "$out" == "toggle volume select-pack install remove" ]]'

out=$(run 'for k in toggle volume select-pack install remove; do printf "%s=%s\n" "$k" "${MODULE_LABEL[$k]}"; done')
expected=$'toggle=Toggle\nvolume=Volume\nselect-pack=Select Pack\ninstall=Install\nremove=Remove'
check "A2 label 正确" '[[ "$out" == "$expected" ]]'

out=$(run 'for k in toggle volume select-pack install remove; do printf "%s=%s|%s\n" "$k" "${MODULE_ICON[$k]}" "${MODULE_STATUS[$k]}"; done')
expected=$'toggle=󰌌|toggle:mechsim\nvolume=󰕾|cmd:echo $(mechsim vol | cut -d \' \' -f2)\nselect-pack=󰉋|\ninstall=󰇚|\nremove=󰆴|'
check "A2b 图标与状态正确" '[[ "$out" == "$expected" ]]'

out=$(run 'printf "%s" "${MODULE_NAME:-}"')
check "A3 MODULE_NAME 为 Keystroke" '[[ "$out" == "Keystroke" ]]'

out=$(run 'for f in handle_toggle handle_volume handle_select_pack handle_install handle_remove; do declare -F "$f" || exit 1; done')
check "A4 五个 handler 均存在" '[[ $? -eq 0 ]]'

# ---------------- B: toggle ----------------

reset
out=$(run 'handle_toggle')
check "B1 toggle 调用 mechsim toggle" 'grep -qx "mechsim:toggle" "$LOG"'
check "B1b toggle 成功不重复通知" '[[ ! -s "$NOTIFY_LOG" ]]'

reset
out=$(MOCK_FAIL=toggle run 'handle_toggle')
check "B2 toggle 失败通知 critical" 'grep -q "system|critical|Keystroke|.*toggle failed" "$NOTIFY_LOG"'

reset
out=$(MECHSIM_CMD=/no/such/mechsim run 'handle_toggle')
check "B3 mechsim 缺失通知 critical" 'grep -q "system|critical|Keystroke|mechsim not found" "$NOTIFY_LOG"'

# ---------------- C: volume ----------------

reset
out=$(MOCK_YAD_VALUE=70 run 'handle_volume')
check "C1 yad 滑块不启用实时输出" 'grep -q "^yad:.*--scale.*--value=50" "$LOG" && ! grep -q -- "--print-partial" "$LOG"'
check "C1b 确认后单次写入 70" '[[ $(grep -c "^mechsim:vol " "$LOG") -eq 1 ]] && grep -qx "mechsim:vol 70" "$LOG"'
check "C1c 单次写入保留会话总线供 mechsim 通知" '[[ "$(sort -u "$DBUS_LOG")" == "dbus=test-session-bus" ]] && [[ ! -s "$NOTIFY_LOG" ]]'

reset
out=$(MOCK_YAD_VALUE=50 run 'handle_volume')
check "C2 值未变化不调用 mechsim vol" '! grep -q "^mechsim:vol " "$LOG" && [[ ! -s "$NOTIFY_LOG" ]]'

reset
out=$(MOCK_YAD_VALUE=70 MOCK_YAD_STATUS=1 run 'handle_volume')
check "C3 取消不写入也不回滚" '! grep -q "^mechsim:vol " "$LOG" && [[ ! -s "$NOTIFY_LOG" ]]'

reset
out=$(MOCK_YAD_VALUE=101 run 'handle_volume')
check "C4 越界值拒绝并 info 提示" 'grep -q "info|low|Keystroke|Volume must be 0-100" "$NOTIFY_LOG" && ! grep -q "^mechsim:vol " "$LOG"'

reset
out=$(MOCK_YAD_VALUE=abc run 'handle_volume')
check "C4b 非数字值拒绝并 info 提示" 'grep -q "info|low|Keystroke|Volume must be 0-100" "$NOTIFY_LOG" && ! grep -q "^mechsim:vol " "$LOG"'

reset
out=$(MOCK_VOL_LINE="volume: n/a" run 'handle_volume')
check "C5 当前音量不可用 info 提示且不拉起 yad" 'grep -q "info|low|Keystroke|Volume control is not available" "$NOTIFY_LOG" && ! grep -q "^yad:" "$LOG"'

reset
out=$(YAD=/no/such/yad run 'handle_volume')
check "C6 缺 yad 通知 critical" 'grep -q "system|critical|Keystroke|yad not found" "$NOTIFY_LOG" && ! grep -q "^yad:" "$LOG"'

reset
out=$(MOCK_YAD_VALUE=70 MOCK_FAIL=vol run 'handle_volume')
check "C7 写入失败通知 critical" 'grep -q "system|critical|Keystroke|.*volume write failed" "$NOTIFY_LOG" && [[ $(grep -c "^mechsim:vol " "$LOG") -eq 1 ]]'

# ---------------- D: select-pack ----------------

reset
printf '  pack two (blue)' > "$SUB_FILE"
out=$(run 'handle_select_pack')
check "D1 列出 pack 并显示当前选中" 'grep -q "sub|Select Pack|Current: pack-one (fr4)" "$CALL_LOG"'
check "D1b 切换选中的 pack" 'grep -qx "mechsim:pack pack two (blue)" "$LOG"'
check "D1c 成功不重复通知" '[[ ! -s "$NOTIFY_LOG" ]]'

reset
printf '✓ pack-one (fr4)' > "$SUB_FILE"
out=$(run 'handle_select_pack')
check "D2 选择当前项不重复 pack" '! grep -q "^mechsim:pack " "$LOG"'

reset
out=$(MOCK_SUB_CANCEL=1 run 'handle_select_pack')
check "D3 取消选择不切换" '! grep -q "^mechsim:pack " "$LOG" && [[ ! -s "$NOTIFY_LOG" ]]'

reset
: > "$PACKS_FILE"
out=$(run 'handle_select_pack')
check "D4 无 pack 时 info 提示" 'grep -q "info|low|Keystroke|No sound packs installed" "$NOTIFY_LOG" && ! grep -q "^sub|" "$CALL_LOG"'

reset
printf '  pack two (blue)' > "$SUB_FILE"
out=$(MOCK_FAIL=pack run 'handle_select_pack')
check "D5 切换失败通知 critical" 'grep -q "system|critical|Keystroke|.*pack switch failed" "$NOTIFY_LOG"'

# ---------------- E: install ----------------

reset
out=$(run 'handle_install')
check "E1 空输入回退 yazi 选择 zip 并安装" 'grep -q "^term:" "$LOG" && grep -q "^yazi:" "$LOG" && grep -qx "mechsim:install $MOCK_PICK" "$LOG"'
check "E1b 安装经 pkexec 提权" 'grep -q "^pkexec:.*mechsim install $MOCK_PICK" "$LOG"'
check "E1c 安装成功通知 normal" 'grep -q "system|normal|Keystroke|installed from $MOCK_PICK" "$NOTIFY_LOG"'

reset
printf 'custom pack' > "$INPUT_FILE"
out=$(run 'handle_install')
check "E2 本地 zip 可选名称传给 install" 'grep -q "^pkexec:.*mechsim install $MOCK_PICK custom pack" "$LOG" && grep -qx "mechsim:install $MOCK_PICK custom pack" "$LOG"'

reset
out=$(MOCK_PICK= run 'handle_install')
check "E3 取消选择 zip 不安装" '! grep -q "^mechsim:install" "$LOG" && [[ ! -s "$NOTIFY_LOG" ]]'

reset
out=$(MOCK_NAME_CANCEL=1 run 'handle_install')
check "E4 取消名称输入不安装" '! grep -q "^mechsim:install" "$LOG" && [[ ! -s "$NOTIFY_LOG" ]]'

reset
out=$(MOCK_LINK_CANCEL=1 run 'handle_install')
check "E4b 取消链接输入不安装" '! grep -q "^mechsim:install" "$LOG" && [[ ! -s "$NOTIFY_LOG" ]]'

reset
out=$(MOCK_FAIL=install run 'handle_install')
check "E5 安装失败通知 critical" 'grep -q "system|critical|Keystroke|.*install failed: bad zip" "$NOTIFY_LOG"'

reset
out=$(TERMINAL=/no/such/term YAZI_CMD=/no/such/yazi MOCK_PICK="$TMP/fallback.zip" run 'handle_install')
check "E6 yazi 不可用时回退 yad" 'grep -q "^yad:.*--file-filter=.*\*\.zip" "$LOG" && grep -qx "mechsim:install $TMP/fallback.zip" "$LOG"'

reset
out=$(TERMINAL=/no/such/term YAZI_CMD=/no/such/yazi YAD=/no/such/yad run 'handle_install')
check "E7 无可用文件选择器通知 critical" 'grep -q "system|critical|Keystroke|.*Yazi or yad not found" "$NOTIFY_LOG" && ! grep -q "^mechsim:install" "$LOG"'

reset
printf 'mechvibes://install/mv-29262f2ca2114279a6d6ab372da3f2d7' > "$LINK_FILE"
printf 'fake zip' > "$TMP/fake.zip"
out=$(MOCK_CURL_SRC="$TMP/fake.zip" run 'handle_install')
tmpzip=$(grep '^curl-out:' "$LOG" | sed 's/^curl-out://')
check "E8 mechvibes 链接解析并下载正确 zip" 'grep -q "^curl:.*https://mechvibes.com/api/sound-packs/mv-29262f2ca2114279a6d6ab372da3f2d7/download" "$LOG"'
check "E8b 下载后经 pkexec 安装并跳过名称输入" 'grep -q "^pkexec:.*mechsim install $tmpzip" "$LOG" && grep -qx "mechsim:install $tmpzip" "$LOG" && ! grep -q "^input|Pack Name" "$CALL_LOG"'
check "E8c 临时 zip 清理" '[[ -n "$tmpzip" && ! -e "$tmpzip" ]]'
check "E8d 下载安装成功通知 normal" 'grep -q "system|normal|Keystroke|installed from $tmpzip" "$NOTIFY_LOG"'

reset
printf 'mechvibes://install/not-a-valid-id' > "$LINK_FILE"
out=$(run 'handle_install')
check "E9 非法 mechvibes 链接 info 提示" 'grep -q "info|low|Keystroke|Invalid mechvibes install link" "$NOTIFY_LOG" && ! grep -q "^curl:" "$LOG" && ! grep -q "^mechsim:install" "$LOG"'

reset
printf 'mechvibes://install/mv-29262f2ca2114279a6d6ab372da3f2d7' > "$LINK_FILE"
printf 'fake zip' > "$TMP/fake.zip"
out=$(MOCK_CURL_SRC="$TMP/fake.zip" MOCK_CURL_FAIL=1 run 'handle_install')
bz=$(grep '^curl-out:' "$LOG" | sed 's/^curl-out://')
check "E10 下载失败通知 critical" 'grep -q "system|critical|Keystroke|.*404" "$NOTIFY_LOG" && ! grep -q "^mechsim:install" "$LOG"'
check "E10b 下载失败清理临时文件" '[[ -n "$bz" && ! -e "$bz" ]]'

reset
printf 'mechvibes://install/mv-29262f2ca2114279a6d6ab372da3f2d7' > "$LINK_FILE"
printf 'fake zip' > "$TMP/fake.zip"
out=$(MOCK_CURL_SRC="$TMP/fake.zip" MOCK_FAIL=install run 'handle_install')
tmpzip=$(grep '^curl-out:' "$LOG" | sed 's/^curl-out://')
check "E11 下载后安装失败通知 critical 并清理" 'grep -q "system|critical|Keystroke|.*install failed: bad zip" "$NOTIFY_LOG" && [[ -n "$tmpzip" && ! -e "$tmpzip" ]]'

reset
printf 'mechvibes://install/mv-29262f2ca2114279a6d6ab372da3f2d7' > "$LINK_FILE"
out=$(CURL_CMD=/no/such/curl run 'handle_install')
check "E12 缺 curl 通知 critical" 'grep -q "system|critical|Keystroke|curl not found" "$NOTIFY_LOG" && ! grep -q "^mechsim:install" "$LOG"'

reset
printf 'not-a-link-or-zip' > "$LINK_FILE"
out=$(run 'handle_install')
check "E13 非法输入 info 提示" 'grep -q "info|low|Keystroke|Paste a mechvibes://install/... link or a local .zip path" "$NOTIFY_LOG" && ! grep -q "^mechsim:install" "$LOG"'

reset
printf 'mechvibes://install/mv-29262f2ca2114279a6d6ab372da3f2d7' > "$LINK_FILE"
printf 'fake zip' > "$TMP/fake.zip"
out=$(MOCK_CURL_SRC="$TMP/fake.zip" MOCK_FAIL=pkexec run 'handle_install')
tmpzip=$(grep '^curl-out:' "$LOG" | sed 's/^curl-out://')
check "E14 pkexec 授权失败通知 critical 并清理临时 zip" 'grep -q "system|critical|Keystroke|.*Not authorized" "$NOTIFY_LOG" && [[ -n "$tmpzip" && ! -e "$tmpzip" ]] && ! grep -q "^mechsim:install" "$LOG"'

# ---------------- F: remove ----------------

reset
printf '  pack two (blue)' > "$SUB_FILE"
out=$(run 'handle_remove')
check "F1 选择 pack 并确认" 'grep -q "sub|Remove Pack|Current: pack-one (fr4)" "$CALL_LOG" && grep -q "confirm|Remove sound pack \"pack two (blue)\"?" "$CALL_LOG"'
check "F1b 经 pkexec 调用 mechsim remove" 'grep -q "^pkexec:.*mechsim remove pack two (blue)" "$LOG" && grep -qx "mechsim:remove pack two (blue)" "$LOG"'
check "F1c 删除成功通知 normal" 'grep -q "system|normal|Keystroke|removed '\''pack two (blue)'\'' from /tmp" "$NOTIFY_LOG"'

reset
printf '  pack two (blue)' > "$SUB_FILE"
out=$(MOCK_CONFIRM=No run 'handle_remove')
check "F2 确认拒绝不执行 pkexec" 'grep -q "^confirm|" "$CALL_LOG" && ! grep -q "^pkexec:" "$LOG"'

reset
out=$(MOCK_SUB_CANCEL=1 run 'handle_remove')
check "F3 取消选择不确认也不删除" '! grep -q "^confirm|" "$CALL_LOG" && ! grep -q "^pkexec:" "$LOG"'

reset
printf '  pack two (blue)' > "$SUB_FILE"
out=$(MOCK_FAIL=pkexec run 'handle_remove')
check "F4 pkexec 失败通知 critical" 'grep -q "system|critical|Keystroke|.*Not authorized" "$NOTIFY_LOG" && ! grep -q "^mechsim:remove" "$LOG"'

reset
printf '  pack two (blue)' > "$SUB_FILE"
out=$(MOCK_FAIL=remove run 'handle_remove')
check "F5 删除失败通知 critical" 'grep -q "system|critical|Keystroke|.*remove failed" "$NOTIFY_LOG"'

printf '\n%d passed, %d failed\n' "$pass" "$fail"
((fail == 0))
