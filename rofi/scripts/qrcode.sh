#!/usr/bin/env bash

ROFI_DIR="$(dirname "$(dirname "$0")")"
WORK_DIR="$(dirname "$ROFI_DIR")"

MODULE_THEME="$ROFI_DIR/applets/type-1/style-2.rasi"
MODULE_NAME="󰐲 QR Code"
MODULE_MESG="generate / scan QR codes"

source "$(dirname "$0")"/util.sh
source "$(dirname "$0")"/lib-module.sh
source "$WORK_DIR/utils/notify.sh"

QR_TOOL="$WORK_DIR/tools/qrcode.sh"
YAD="${YAD:-yad}"
XCLIP="${XCLIP:-xclip}"
XOPEN="${XOPEN:-xdg-open}"

_notify() { system-notify "${1:-normal}" "QR Code" "$2"; }

_trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

# 生成/扫描入口 (无状态列)
module_parse <<'MODULES'
text|󰐲|Generate from text|
clipboard|󰆒|Generate from clipboard|
multiline|󰪷|Generate multi-line text|
scan-clipboard|󰥷|Scan clipboard image|
scan-file|󰝰|Scan image file|
open-dir|󰝰|Open output folder|
MODULES

_generate() {
    local text="$1" errf png rc msg
    [[ -n "${text//[[:space:]]/}" ]] || return 0

    errf=$(mktemp) || return 1
    png=$(printf '%s' "$text" | "$QR_TOOL" generate 2>"$errf")
    rc=$?
    if ((rc != 0)); then
        msg=$(<"$errf")
        rm -f "$errf"
        _notify critical "${msg:-QR generation failed}"
        return 1
    fi
    rm -f "$errf"
    _show_qr "$png" "$text"
}

handle_text() {
    local text
    text=$(module_input "QR Code" "Text or URL") || return 0
    text=$(_trim "$text")
    [[ -n "$text" ]] || return 0
    _generate "$text"
}

handle_clipboard() {
    local kind text
    kind=$("$QR_TOOL" clip-kind 2>/dev/null) || kind=empty
    case "$kind" in
    image)
        info-notify normal "Clipboard contains an image. Use Scan clipboard image."
        return 0
        ;;
    empty)
        info-notify normal "Clipboard has no text."
        return 0
        ;;
    esac
    text=$("$QR_TOOL" clip-text 2>/dev/null) || text=""
    [[ -n "${text//[[:space:]]/}" ]] || {
        info-notify normal "Clipboard has no text."
        return 0
    }
    _generate "$text"
}

handle_multiline() {
    command -v "$YAD" >/dev/null 2>&1 || {
        _notify critical "Multi-line editor requires yad."
        return 1
    }
    local out text
    out=$("$YAD" --form --title="QR Code" --width=520 --height=320 \
        --field="Text:TXT" --separator=$'\x1f' 2>/dev/null) || return 0
    text="${out%$'\x1f'}"
    text="${text%$'\r'}"
    text="${text%$'\n'}"
    [[ -n "${text//[[:space:]]/}" ]] || return 0
    _generate "$text"
}

handle_scan_clipboard() {
    local text rc
    text=$("$QR_TOOL" scan-clipboard 2>/dev/null)
    rc=$?
    case "$rc" in
    0) _show_text "$text" ;;
    2) info-notify normal "Clipboard contains no image." ;;
    *) info-notify normal "No QR code found in clipboard image." ;;
    esac
}

handle_scan_file() {
    command -v "$YAD" >/dev/null 2>&1 || {
        _notify critical "Image picker requires yad."
        return 1
    }
    local dir img text rc
    dir=$("$QR_TOOL" dir 2>/dev/null) || dir="$HOME"
    img=$("$YAD" --file --title="Select QR image" --filename="$dir/" \
        --file-filter="Images | *.png *.jpg *.jpeg *.webp *.bmp *.gif" 2>/dev/null) || return 0
    [[ -f "$img" ]] || return 0
    text=$("$QR_TOOL" scan "$img" 2>/dev/null)
    rc=$?
    if ((rc != 0)); then
        info-notify normal "No QR code found in selected image."
        return 0
    fi
    _show_text "$text"
}

handle_open_dir() {
    local dir
    dir=$("$QR_TOOL" dir 2>/dev/null) || {
        _notify critical "Cannot create output directory."
        return 1
    }
    ("$XOPEN" "$dir" >/dev/null 2>&1 &)
    return 0
}

_show_qr() {
    local png="$1" text="$2" bytes rc
    bytes=$(printf '%s' "$text" | wc -c | tr -d ' ')

    if ! command -v "$YAD" >/dev/null 2>&1; then
        ("$XOPEN" "$png" >/dev/null 2>&1 &)
        _notify normal "Saved: $png"
        return 0
    fi

    # yad --size=fit 在"窗口比图大"时会把图缩到初始化阶段的临时小尺寸且不再恢复
    # (picture_fit_to_window 只在 factor < 1 时缩放), 故用 orig 按原像素显示.
    "$YAD" --picture --filename="$png" --size=orig --width=380 --height=420 \
        --title="QR Code" --text="${bytes} bytes" \
        --button="Copy image:2" --button="Copy path:3"
    rc=$?

    case "$rc" in
    2)
        if command -v "$XCLIP" >/dev/null 2>&1; then
            "$XCLIP" -selection clipboard -t image/png -i "$png" 2>/dev/null && _notify low "Image copied to clipboard"
        else
            _notify normal "xclip not installed."
        fi
        ;;
    3)
        if command -v "$XCLIP" >/dev/null 2>&1; then
            printf '%s' "$png" | "$XCLIP" -selection clipboard 2>/dev/null && _notify low "Path copied to clipboard"
        else
            _notify normal "xclip not installed."
        fi
        ;;
    esac
}

_qr_kind() {
    local t="${1,,}"
    case "$t" in
    http://* | https://*) printf 'url' ;;
    mailto:*) printf 'email' ;;
    geo:*) printf 'geo' ;;
    webcal://* | webcal:*) printf 'webcal' ;;
    tel:*) printf 'phone' ;;
    sms:* | smsto:*) printf 'sms' ;;
    wifi:*) printf 'wifi' ;;
    begin:vcard*) printf 'vcard' ;;
    mecard:*) printf 'mecard' ;;
    otpauth://*) printf 'otp' ;;
    bitcoin:*) printf 'bitcoin' ;;
    begin:vevent* | begin:vcalendar*) printf 'calendar' ;;
    *) printf 'text' ;;
    esac
}

_kind_label() {
    case "$1" in
    url) printf 'URL' ;;
    email) printf 'Email' ;;
    geo) printf 'Location' ;;
    webcal) printf 'Calendar' ;;
    phone) printf 'Phone' ;;
    sms) printf 'SMS' ;;
    wifi) printf 'Wi-Fi' ;;
    vcard) printf 'vCard' ;;
    mecard) printf 'MECARD' ;;
    otp) printf 'OTP' ;;
    bitcoin) printf 'Bitcoin' ;;
    calendar) printf 'Calendar' ;;
    *) printf 'Text' ;;
    esac
}

# 只对桌面注册了 handler 的 scheme 调 xdg-open, 避免弹 "无法打开" 错误框
_open_scheme() {
    local uri="$1" scheme handler
    scheme="${uri%%:*}"
    scheme="${scheme,,}"
    handler=$(xdg-mime query default "x-scheme-handler/$scheme" 2>/dev/null) || return 1
    [[ -n "$handler" ]] || return 1
    ("$XOPEN" "$uri" >/dev/null 2>&1 &)
    return 0
}

# WIFI/MECARD 的 \; \: \, \\ 转义 → 占位符, 按 ; 切分后再还原
_protect_sep() {
    local s="$1"
    s="${s//\\\\/$'\x01'}"
    s="${s//\\;/$'\x02'}"
    s="${s//\\:/$'\x03'}"
    s="${s//\\,/$'\x04'}"
    printf '%s' "$s"
}

_restore_sep() {
    local s="$1"
    s="${s//$'\x01'/\\}"
    s="${s//$'\x02'/;}"
    s="${s//$'\x03'/:}"
    s="${s//$'\x04'/,}"
    printf '%s' "$s"
}

_wifi_value() {
    local payload="$1" want="$2" s part key val
    local -a parts
    s=$(_protect_sep "${payload:5}")
    IFS=';' read -r -a parts <<<"$s"
    for part in "${parts[@]}"; do
        key="${part%%:*}"
        [[ "${key^^}" == "$want" ]] || continue
        val="${part#*:}"
        _restore_sep "$val"
        return 0
    done
    return 1
}

_wifi_info() {
    local payload="$1" ssid sec pass hidden
    ssid=$(_wifi_value "$payload" S) || return 1
    sec=$(_wifi_value "$payload" T) || sec=""
    pass=$(_wifi_value "$payload" P) || pass=""
    hidden=$(_wifi_value "$payload" H) || hidden=""
    printf 'SSID: %s\n' "$ssid"
    [[ -n "$sec" ]] && printf 'Security: %s\n' "$sec"
    [[ -n "$pass" ]] && printf 'Password: %s\n' "$pass"
    [[ "${hidden,,}" == "true" ]] && printf 'Hidden: yes\n'
    return 0
}

_vcard_info() {
    local payload="$1" line key val name="" tel="" email="" org=""
    while IFS= read -r line; do
        line="${line%$'\r'}"
        [[ "$line" == " "* || "$line" == $'\t'* ]] && continue
        key="${line%%:*}"
        val="${line#*:}"
        case "${key^^}" in
        FN*) [[ -z "$name" ]] && name="$val" ;;
        N | N\;*) [[ -z "$name" ]] && {
            local fam giv
            IFS=';' read -r fam giv _ <<<"$val"
            name="$giv $fam"
            name="${name# }"
        } ;;
        *TEL*) [[ -z "$tel" ]] && tel="$val" ;;
        *EMAIL*) [[ -z "$email" ]] && email="$val" ;;
        ORG*) [[ -z "$org" ]] && org="$val" ;;
        esac
    done <<<"$payload"
    [[ -n "$name$tel$email$org" ]] || return 1
    [[ -n "$name" ]] && printf 'Name: %s\n' "$name"
    [[ -n "$tel" ]] && printf 'Phone: %s\n' "$tel"
    [[ -n "$email" ]] && printf 'Email: %s\n' "$email"
    [[ -n "$org" ]] && printf 'Org: %s\n' "$org"
    return 0
}

_mecard_info() {
    local payload="$1" s part key val name="" tel="" email="" org=""
    local -a parts
    s=$(_protect_sep "${payload:7}")
    IFS=';' read -r -a parts <<<"$s"
    for part in "${parts[@]}"; do
        key="${part%%:*}"
        val=$(_restore_sep "${part#*:}")
        case "${key^^}" in
        N) [[ -z "$name" ]] && {
            local fam giv
            IFS=',' read -r fam giv _ <<<"$val"
            name="$giv $fam"
            name="${name# }"
        } ;;
        TEL) [[ -z "$tel" ]] && tel="$val" ;;
        EMAIL) [[ -z "$email" ]] && email="$val" ;;
        ORG) [[ -z "$org" ]] && org="$val" ;;
        esac
    done
    [[ -n "$name$tel$email$org" ]] || return 1
    [[ -n "$name" ]] && printf 'Name: %s\n' "$name"
    [[ -n "$tel" ]] && printf 'Phone: %s\n' "$tel"
    [[ -n "$email" ]] && printf 'Email: %s\n' "$email"
    [[ -n "$org" ]] && printf 'Org: %s\n' "$org"
    return 0
}

_otp_query() {
    local payload="$1" want="$2" rest query kv key val
    local -a kvs
    rest="${payload#*://}"
    [[ "$rest" == *\?* ]] || return 1
    query="${rest#*\?}"
    IFS='&' read -r -a kvs <<<"$query"
    for kv in "${kvs[@]}"; do
        key="${kv%%=*}"
        val="${kv#*=}"
        [[ "$key" == "$want" ]] && {
            printf '%s' "$val"
            return 0
        }
    done
    return 1
}

_otp_info() {
    local payload="$1" rest type label issuer="" account="" secret
    secret=$(_otp_query "$payload" secret) || return 1
    rest="${payload#*://}"
    type="${rest%%/*}"
    label="${rest#*/}"
    label="${label%%\?*}"
    issuer=$(_otp_query "$payload" issuer) || issuer=""
    if [[ "$label" == *:* ]]; then
        [[ -z "$issuer" ]] && issuer="${label%%:*}"
        account="${label#*:}"
    else
        account="$label"
    fi
    printf 'Type: %s\n' "${type^^}"
    [[ -n "$issuer" ]] && printf 'Issuer: %s\n' "$issuer"
    [[ -n "$account" ]] && printf 'Account: %s\n' "$account"
    printf 'Secret: ••••••\n'
    return 0
}

_copy_text() {
    command -v "$XCLIP" >/dev/null 2>&1 || {
        _notify normal "xclip not installed."
        return 0
    }
    printf '%s' "$1" | "$XCLIP" -selection clipboard 2>/dev/null && _notify low "Copied to clipboard"
}

_show_dialog() {
    local body="$1" label="$2" l1="$3" v1="$4" l2="${5:-}" v2="${6:-}" rc
    local -a buttons=(--button="$l1:2")
    [[ -n "$l2" ]] && buttons+=(--button="$l2:3")
    buttons+=(--button="Close:1")

    if ! command -v "$YAD" >/dev/null 2>&1; then
        _notify normal "Decoded QR — $label" "$body"
        return 0
    fi

    printf '%s' "$body" | "$YAD" --text-info --title="Decoded QR — $label" --width=560 --height=320 --wrap "${buttons[@]}"
    rc=$?
    case "$rc" in
    2) _copy_text "$v1" ;;
    3) [[ -n "$l2" ]] && _copy_text "$v2" ;;
    esac
}

_show_text() {
    local text="$1" kind
    kind=$(_qr_kind "$text")

    case "$kind" in
    url | email | geo | webcal | phone | sms | bitcoin)
        _open_scheme "$text" && return 0
        _show_dialog "$text" "$(_kind_label "$kind")" "Copy text" "$text"
        ;;
    wifi)
        local info pass
        if info=$(_wifi_info "$text"); then
            pass=$(_wifi_value "$text" P) || pass=""
            if [[ -n "$pass" ]]; then
                _show_dialog "$info" "Wi-Fi" "Copy password" "$pass" "Copy raw" "$text"
            else
                _show_dialog "$info" "Wi-Fi" "Copy raw" "$text"
            fi
        else
            _show_dialog "$text" "Wi-Fi" "Copy text" "$text"
        fi
        ;;
    vcard | mecard)
        local info
        if [[ "$kind" == vcard ]]; then
            info=$(_vcard_info "$text")
        else
            info=$(_mecard_info "$text")
        fi
        if [[ -n "$info" ]]; then
            _show_dialog "$info" "$(_kind_label "$kind")" "Copy raw" "$text"
        else
            _show_dialog "$text" "$(_kind_label "$kind")" "Copy text" "$text"
        fi
        ;;
    otp)
        local info secret
        if info=$(_otp_info "$text"); then
            secret=$(_otp_query "$text" secret) || secret=""
            _show_dialog "$info" "OTP" "Copy secret" "$secret" "Copy raw" "$text"
        else
            _show_dialog "$text" "OTP" "Copy text" "$text"
        fi
        ;;
    *)
        _show_dialog "$text" "$(_kind_label "$kind")" "Copy text" "$text"
        ;;
    esac
}

[[ "${QRCODE_NO_DISPATCH:-}" == 1 ]] || module_loop
