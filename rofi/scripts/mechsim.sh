#!/usr/bin/env bash

ROFI_DIR="$(dirname "$(dirname "$0")")"
WORK_DIR="$(dirname "$ROFI_DIR")"

MODULE_THEME="$ROFI_DIR/applets/type-1/style-2.rasi"
MODULE_NAME="Keystroke"
MODULE_MESG="Keyboard sound effects (mechsim)"
MODULE_WIDTH=450
MODULE_COLUMN_GAP="                 "

MECHSIM_CMD="${MECHSIM_CMD:-mechsim}"
YAD="${YAD:-yad}"
YAZI_CMD="${YAZI_CMD:-yazi}"
PKEXEC="${PKEXEC:-pkexec}"
TERMINAL="${TERMINAL:-kitty}"
CURL_CMD="${CURL_CMD:-curl}"

source "$(dirname "$0")"/util.sh
source "$(dirname "$0")"/lib-module.sh
source "$WORK_DIR/utils/notify.sh"

module_parse <<'MODULES'
toggle|󰌌|Toggle|toggle:mechsim
volume|󰕾|Volume|cmd:echo $(mechsim vol | cut -d ' ' -f2)
select-pack|󰉋|Select Pack|
install|󰇚|Install|
remove|󰆴|Remove|
MODULES

_notify() { system-notify "${1:-normal}" "Keystroke" "$2"; }

_info() { info-notify "${1:-low}" "Keystroke" "$2"; }

_require_mechsim() {
    if ! command -v "$MECHSIM_CMD" >/dev/null 2>&1; then
        _notify critical "mechsim not found"
        return 1
    fi
}

_mechsim() {
    local out err msg rc
    err=$(mktemp)
    out=$("$MECHSIM_CMD" "$@" 2>"$err")
    rc=$?
    if ((rc != 0)); then
        msg=$(<"$err")
        rm -f "$err"
        _notify critical "${msg:-mechsim $* failed}"
        return "$rc"
    fi
    rm -f "$err"
    if [[ -n "$out" ]]; then printf '%s\n' "$out"; fi
    return 0
}

_mechsim_root() {
    local bin out err msg rc
    bin=$(command -v "$MECHSIM_CMD") || {
        _notify critical "mechsim not found"
        return 1
    }
    err=$(mktemp)
    out=$("$PKEXEC" "$bin" "$@" 2>"$err")
    rc=$?
    if ((rc != 0)); then
        msg=$(<"$err")
        rm -f "$err"
        _notify critical "${msg:-pkexec mechsim $* failed (rc=$rc)}"
        return "$rc"
    fi
    rm -f "$err"
    if [[ -n "$out" ]]; then printf '%s\n' "$out"; fi
    return 0
}

_load_packs() {
    local out line name
    PACK_NAMES=()
    PACK_ROWS=()
    PACK_CURRENT=""
    out=$(_mechsim packs) || return 1
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        if [[ "$line" =~ ^[[:space:]]*\*[[:space:]]+(.*)$ ]]; then
            name="${BASH_REMATCH[1]}"
            PACK_CURRENT="$name"
            PACK_ROWS+=("✓ $name")
        elif [[ "$line" =~ ^[[:space:]]+(.*)$ ]]; then
            name="${BASH_REMATCH[1]}"
            PACK_ROWS+=("  $name")
        else
            name="$line"
            PACK_ROWS+=("  $name")
        fi
        PACK_NAMES+=("$name")
    done <<<"$out"
}

_choose_pack() {
    local prompt="$1" dest="$2" chosen idx
    _load_packs || return 1
    if ((${#PACK_NAMES[@]} == 0)); then
        _info low "No sound packs installed"
        return 2
    fi
    chosen=$(printf '%s\n' "${PACK_ROWS[@]}" | module_sub_rofi "$prompt" "Current: ${PACK_CURRENT:-unknown}") || return 3
    [[ -z "$chosen" ]] && return 3
    for idx in "${!PACK_ROWS[@]}"; do
        if [[ "${PACK_ROWS[$idx]}" == "$chosen" ]]; then
            printf -v "$dest" '%s' "${PACK_NAMES[$idx]}"
            return 0
        fi
    done
    return 3
}

_pick_zip() {
    local start="$HOME/Downloads" tmp picked
    [[ -d "$start" ]] || start="$HOME"
    if command -v "${TERMINAL%% *}" >/dev/null 2>&1 &&
        command -v "$YAZI_CMD" >/dev/null 2>&1; then
        tmp=$(mktemp) || return 1
        $TERMINAL "$YAZI_CMD" "$start" --chooser-file="$tmp" 2>/dev/null
        picked=$(cat "$tmp" 2>/dev/null)
        rm -f "$tmp"
        printf '%s' "$picked"
        return 0
    fi
    if command -v "$YAD" >/dev/null 2>&1; then
        picked=$("$YAD" --file --title="Install Sound Pack" --filename="$start/" \
            --file-filter="Sound packs | *.zip *.ZIP" 2>/dev/null) || picked=""
        printf '%s' "$picked"
        return 0
    fi
    _notify critical "Yazi or yad not found for file selection."
    return 1
}

_download_pack() {
    local link="$1" id tmp err msg
    if [[ ! "$link" =~ ^mechvibes://install/(mv-[0-9a-fA-F]{32})$ ]]; then
        _info low "Invalid mechvibes install link"
        return 1
    fi
    id="${BASH_REMATCH[1]}"
    if ! command -v "$CURL_CMD" >/dev/null 2>&1; then
        _notify critical "curl not found"
        return 1
    fi
    tmp=$(mktemp --suffix=.zip) || return 1
    err=$(mktemp) || {
        rm -f "$tmp"
        return 1
    }
    if ! "$CURL_CMD" -fsSL --connect-timeout 10 --max-time 120 -o "$tmp" \
        "https://mechvibes.com/api/sound-packs/$id/download" 2>"$err"; then
        msg=$(<"$err")
        rm -f "$tmp" "$err"
        _notify critical "${msg:-Failed to download sound pack}"
        return 1
    fi
    rm -f "$err"
    if [[ ! -s "$tmp" ]]; then
        rm -f "$tmp"
        _notify critical "Downloaded archive is empty"
        return 1
    fi
    printf '%s\n' "$tmp"
}

handle_toggle() {
    _require_mechsim || return
    _mechsim toggle >/dev/null
}

handle_volume() {
    _require_mechsim || return
    local out cur value rc
    out=$(_mechsim vol) || return
    cur=""
    [[ "$out" =~ ([0-9]+)% ]] && cur="${BASH_REMATCH[1]}"
    if [[ ! "$cur" =~ ^[0-9]+$ ]]; then
        _info low "Volume control is not available"
        return
    fi
    if ! command -v "$YAD" >/dev/null 2>&1; then
        _notify critical "yad not found"
        return
    fi
    value=$("$YAD" --scale --title="Keystroke Volume" --text="Volume" \
        --min-value=0 --max-value=100 --value="$cur" --step=1 2>/dev/null)
    rc=$?
    ((rc == 0)) || return 0
    value="${value//[[:space:]]/}"
    if [[ ! "$value" =~ ^[0-9]{1,3}$ ]] || ((10#$value > 100)); then
        _info low "Volume must be 0-100"
        return
    fi
    value=$((10#$value))
    [[ "$value" == "$cur" ]] && return 0
    _mechsim vol "$value" >/dev/null
}

handle_select_pack() {
    _require_mechsim || return
    local name
    _choose_pack "Select Pack" name || return
    [[ -z "$name" || "$name" == "$PACK_CURRENT" ]] && return
    _mechsim pack "$name" >/dev/null
}

handle_install() {
    _require_mechsim || return
    local input zip name="" out tmp="" rc
    input=$(module_input "Install Pack" "Paste mechvibes://install/... link (empty: choose local zip)" "") || return
    input="${input#"${input%%[![:space:]]*}"}"
    input="${input%"${input##*[![:space:]]}"}"
    if [[ -n "$input" ]]; then
        if [[ "$input" == mechvibes://* ]]; then
            tmp=$(_download_pack "$input") || return
            zip="$tmp"
        elif [[ -f "$input" && "$input" == *.zip ]]; then
            zip="$input"
        else
            _info low "Paste a mechvibes://install/... link or a local .zip path"
            return
        fi
    else
        zip=$(_pick_zip) || return
        [[ -z "$zip" ]] && return
    fi
    if [[ -z "$tmp" ]]; then
        name=$(module_input "Pack Name" "Optional name (leave empty for automatic)" "") || return
        name="${name#"${name%%[![:space:]]*}"}"
        name="${name%"${name##*[![:space:]]}"}"
    fi
    # 安装写入系统音频包目录 /usr/share/mechsim/audio，需要 root (pkexec)
    if [[ -n "$name" ]]; then
        out=$(_mechsim_root install "$zip" "$name")
    else
        out=$(_mechsim_root install "$zip")
    fi
    rc=$?
    [[ -n "$tmp" ]] && rm -f "$tmp"
    ((rc == 0)) || return "$rc"
    _notify normal "${out:-Installed sound pack: ${zip##*/}}"
}

handle_remove() {
    _require_mechsim || return
    local name out
    _choose_pack "Remove Pack" name || return
    module_confirm "Remove sound pack \"$name\"?" || return
    out=$(_mechsim_root remove "$name") || return
    _notify normal "${out:-Removed sound pack: $name}"
}

[[ "${MECHSIM_NO_DISPATCH:-}" == 1 ]] || module_loop
