#!/bin/bash

WORK_DIR=$(dirname "$0")
TERM_EMU=st

term() {
    local emu=${TERM_EMU:-st}

    case "$1" in
    "float")
        shift
        local w=140 h=42
        source "$WORK_DIR"/utils/monitor.sh
        is_portrait && { w=96 h=56; }
        case "$emu" in
        kitty)
            kitty --class float-term \
                -o font_size=10 \
                -o initial_window_width=${w}c \
                -o initial_window_height=${h}c \
                tmux new -s "float-term-$RANDOM" -n main \; set destroy-unattached on &
            ;;
        st)
            st -c float-term -s 14 -g "${w}x${h}+0+0" &
            ;;
        esac
        ;;
    *)
        case "$emu" in
        kitty) kitty "$@" & ;;
        *) "$emu" -e "$@" & ;;
        esac
        ;;
    esac
}

apps() { /bin/bash "$WORK_DIR"/rofi/scripts/launcher 2-1 "$@"; }
mpd() { /bin/bash "$WORK_DIR"/rofi/scripts/mpd.sh "$@"; }
modules() { /bin/bash "$WORK_DIR"/rofi/scripts/module.sh "$@"; }
screenshot() { [ -z "$1" ] && /bin/bash "$WORK_DIR"/rofi/scripts/screenshot.sh || /bin/bash "$WORK_DIR/tools/screenshot.sh" "$@"; }
screencast() { /bin/bash "$WORK_DIR"/rofi/scripts/screencast.sh "$@"; }
emoji() { /bin/bash "$WORK_DIR"/rofi/scripts/emoji.sh "$@"; }
wallpaper() { /bin/bash "$WORK_DIR"/rofi/scripts/wallpaper.sh "$@"; }

powermenu() {
    local type=4
    source "$WORK_DIR"/utils/monitor.sh
    is_portrait && type=2
    /bin/bash "$WORK_DIR"/rofi/scripts/powermenu_t${type}
}

conky_launcher() {
    echo $1
    local action=${1:-toggle}
    local pid=$(pgrep -x conky)

    _launch() {
        conky -U -d &
        sleep 0.5
        xdotool search --class xwallpaper windowlower %@
    }

    case "$action" in
    start) [ -z "$pid" ] && _launch ;;
    stop) [ -n "$pid" ] && pkill conky ;;
    toggle) [ -n "$pid" ] && pkill conky || _launch ;;
    *) return ;;
    esac
}

subcmd=$1
shift

case "$subcmd" in
"term") term $@ ;;
"apps") apps $@ ;;
"powermenu") powermenu $@ ;;
"modules") modules $@ ;;
"mpd") mpd $@ ;;
"screenshot") screenshot $@ ;;
"screencast") screencast $@ ;;
"emoji") emoji $@ ;;
"conky") conky_launcher $@ ;;
"wallpaper") wallpaper $@ ;;
"fm") xdg-open $HOME $@ ;;
esac
