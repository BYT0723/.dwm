#!/bin/bash

WORK_DIR=$(dirname $(realpath "$0"))
TOOLS_DIR="$WORK_DIR/tools"

# conky 是否自启动
CONKY_AUTOSTART=1

# 主题切换触发的 dwm SIGHUP: 只重载状态栏配色, 不重跑整套 autostart
# (避免 autorandr/托盘/守护进程重复重启拖慢切换并引起闪烁).
# marker 由 tools/theme.sh signal_dwm_theme_reload 写入; 超过 1 分钟视为残留.
THEME_RELOAD_MARKER="${THEME_RELOAD_MARKER:-/tmp/dwm-status/theme-reload}"
if [ -f "$THEME_RELOAD_MARKER" ]; then
    if find "$THEME_RELOAD_MARKER" -mmin -1 2>/dev/null | grep -q .; then
        rm -f "$THEME_RELOAD_MARKER"
        /bin/bash "$WORK_DIR/dwm-status.sh" reboot
        exit 0
    fi
    rm -f "$THEME_RELOAD_MARKER"
fi

# 显示器布局初始化
[ -n "$(command -v autorandr)" ] && autorandr --change

# 应用启动/重启助手 (与 tools/theme.sh 共用)
source "$WORK_DIR/utils/launch.sh"

desktop_setting() {
    # 状态栏信息
    /bin/bash $WORK_DIR/dwm-status.sh reboot
    # 窗口合成器 picom (window composer)
    launch check picom "picom --config $HOME/.config/dwm/picom.conf"
    # wallpaper management (xwallpaper daemon + bash random deamon)
    /bin/bash "$TOOLS_DIR"/wallpaper.sh -r &
    # 工坊壁纸开机异步自动更新 (一次性后台任务, 只通知不重设壁纸; 缺省 431960)
    /bin/bash "$TOOLS_DIR"/steam-workshop-auto.sh 431960 &
    # systray sni
    launch check snixembed "snixembed"
    # 状态托盘: mail/rss/notify/proxy/screencast/mpd/docker 图标 (yad)
    launch restart dwm-tray "python3 $WORK_DIR/dwm-tray.py"
    # 启动通知
    launch check dunst "dunst"
    # polkit (polkit-gnome)鉴权
    launch check polkit-gnome "/usr/lib/polkit-gnome/polkit-gnome-authentication-agent-1"
    # batsignal
    launch check batsignal "batsignal -I battery"
    # XSETTINGS 守护 (GTK 主题/字体广播, Firefox 亮暗跟随依赖)
    launch check xsettingsd "xsettingsd"
}

application_launch() {
    # battery manager 电源管理 systray icon
    launch restart power-manager "mate-power-manager"
    # network manager 网络管理 systray icon
    launch restart nm-applet "nm-applet"
    # bluetooth manager 蓝牙管理 systray icon
    launch restart blueman-applet "blueman-applet"
    # pluseaudio systray icon
    launch restart pasystray "pasystray"
    # input method
    fcitx5 -r &
    # launch restart fcitx5 "fcitx5"
    # auto mount
    launch restart udiskie "udiskie -sn"
    # 屏保
    launch restart screen "/bin/bash $TOOLS_DIR/screen.sh"
    # 自动主题切换 (auto=false 时立即退出)
    launch restart theme-auto "/bin/bash $TOOLS_DIR/theme.sh auto"
    # conky (system monitor)
    ((CONKY_AUTOSTART > 0)) && /bin/bash $WORK_DIR/dwm-launcher.sh conky start
    # 音频控制 (暂时先关闭，已有独立功放，不需要ee)
    launch check easyeffects "easyeffects --service-mode --hide-window"
}

keyboard_setting() {
    bash $TOOLS_DIR/keyboard.sh set option-set "caps:escape,altwin:swap_lalt_lwin"
    bash $TOOLS_DIR/keyboard.sh set delay 250
    bash $TOOLS_DIR/keyboard.sh set rate 35
}

check_autorandr_xsetup() {
    local lock=/tmp/dwm-autostart-xsetup-autorandr-checked
    local xsetup=/usr/share/sddm/scripts/Xsetup
    local bin=/usr/local/bin/autorandr-sddm
    local action

    [ -f "$lock" ] && return 0
    : >"$lock"

    command -v autorandr >/dev/null || return 0
    if [ ! -f "$bin" ]; then
        pkexec /bin/sh -c "printf '%s\n' '#!/bin/sh' 'HOME=$HOME XDG_CONFIG_HOME=${XDG_CONFIG_HOME:-$HOME/.config} autorandr --change' >>\"$bin\" && chmod +x \"$bin\""
    fi

    grep -qF "$bin" "$xsetup" 2>/dev/null && return 0
    action=$(notify-send -u critical -A 'edit,编辑文件' "SDDM Xsetup" "点击去配置SDDM显示器")
    [ -n "$action" ] && pkexec /bin/sh -c "echo \"$bin\" >>\"$xsetup\""
}

keyboard_setting
desktop_setting
application_launch
check_autorandr_xsetup
