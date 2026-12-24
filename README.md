# .dwm — DWM 辅助脚本集

> DWM 平铺桌面的一套 Shell 脚本：状态栏、rofi 启动器/电源/模块菜单、壁纸引擎（xwallpaper）、亮暗主题自动切换、锁屏/DPMS、截图录屏、代理/音乐/下载等日常工具。

仓库位置约定为 `~/.dwm`（脚本内多处用 `$(dirname "$0")` 相对定位，`tests/*.sh` 默认 `SCRIPT="$HOME/.dwm/..."`）。详细 source 依赖、函数调用链见 [AGENTS.md](./AGENTS.md)，改脚本后须同步更新它。

## Quick Start

1. 克隆到固定位置：
   ```bash
   git clone <repo> ~/.dwm
   ```
2. 安装外部依赖与字体（见下方 §依赖 / §字体）：
   ```bash
   bash ~/.dwm/prepare.sh
   ```
   `prepare.sh` 检查并按需用 `pacman` 安装缺失的官方源包（含字体包），并把 `rofi/fonts/` 复制到 `${XDG_DATA_HOME:-~/.local/share}/fonts/` 后刷新字体缓存。自定义源码构建依赖 `i3lock-color`（GitHub `BYT0723/i3lock-color` fork，提供 `i3lock`）、`xwallpaper`、`snixembed`、`dwm`（需支持 SIGUSR1 重载）不在 pacman 源中，需自行编译放入 PATH；缺失时脚本会列出并非零退出。
3. 接入 DWM 启动（`autostart.sh` 即入口，负责 picom/dunst/xsettingsd/壁纸/状态栏/主题 daemon）：
   - 在 `~/.xinitrc` / dwm 启动处加 `bash ~/.dwm/autostart.sh &`，或按需 source 其中片段。
   - 主题自动切换由 `tools/theme.sh auto` daemon 负责（`auto=false` 时自动退出）。
4. 验证：`bash ~/.dwm/dwm-status.sh &` 后状态栏应出现；`bash ~/.dwm/dwm-launcher.sh apps` 应弹出 rofi。

## Commands

| 命令 | 说明 |
| ---- | ---- |
| `bash prepare.sh` | 检查并安装缺失的官方源依赖、复制 `rofi/fonts/` 并刷新字体缓存；检查自定义源码构建命令 |
| `bash autostart.sh` | DWM 启动入口（合成器/通知/XSETTINGS/壁纸/状态栏/DPMS/主题 daemon） |
| `bash dwm-launcher.sh {apps\|powermenu\|modules\|...}` | 快捷键分发 → rofi 菜单（横/竖屏自动选 powermenu type）；`apps [<type>-<style>]` 可指定启动器外观，如 `apps 1-2` |
| `bash dwm-status.sh [reboot\|reboot-daemon\|reboot-refresh]` | 状态栏 daemon + 刷新循环（`xsetroot -name`） |
| `bash dwm-statuscmd.sh` | 状态栏点击事件分发（音量/亮度/日历/mpd/...）；systray 图标的左键/右键菜单也走这里 |
| `python3 dwm-tray.py` | 状态托盘 daemon：mail/rss/notify/proxy/screencast/mpd/docker 七个 StatusNotifierItem（经 snixembed 落到 XEmbed；图标/角标内存绘制，hover 计数/曲名，点击转发 `dwm-statuscmd.sh`） |
| `bash tools/theme.sh {apply light\|dark \| auto [on\|off] \| check}` | 主题切换；`auto` 为日出日落 daemon（60s 轮询，挂起/锁屏安全） |
| `bash tools/wallpaper.sh -m <monitor\|组> {next\|select}`；`-r`；`--theme <mode>` | 壁纸：下一张/选择；daemon 轮换；跟随主题色调切换 |
| `bash tools/lock.sh {lock\|suspend}` | 锁屏（i3lock）/挂起；锁屏期间武装 DPMS（30s 灭屏）、暂停音乐、按 sink 静音全部输出、STOP `xwallpaperd` 防 DPMS 回弹 |
| `source tools/monitor-brightness.sh`（`read_brightness`/`set_brightness`） | 单屏亮度：eDP 走 `brightnessctl`，外接屏走 `ddcutil setvcp 10`（DP aux 总线回退 + bus 文件缓存） |
| `bash tests/<name>_test.sh` | 回归测试（完整列表 `ls tests/*_test.sh`；全部零外部显示依赖，mock xrandr/ddcutil 等外部命令） |

常用 rofi 入口（`rofi/scripts/` 均为 `module_loop` 注册表菜单，`key|icon|label|status` 四列，见 AGENTS.md §Rofi 模块注册表规范）：`module.sh`（系统总控）、`theme.sh`（主题/亮度/过渡锚点）、`wallpaper.sh`（壁纸/组/随机参数）、`quicklinks-mode.sh`（书签+`@引擎`搜索）、`mpd.sh`（音乐+封面）、`yt-dlp-wrapper.sh`（下载）、`media-transform.sh`（图片镜像/旋转）、`mechsim.sh`（键盘音效）、`screenshot.sh` / `screencast.sh` / `sing-box.sh` / `scrcpy.sh` / `sddm.sh` / `media-scraping.sh` / `notification.sh` / `emoji.sh`。

## Architecture

```
DWM 启动 → autostart.sh ─┬─ picom / dunst / xsettingsd / snixembed / lxpolkit / batsignal
                         ├─ nm-applet / pasystray / fcitx5 / udiskie
                         ├─ screen.sh (xss-lock 空闲锁屏链路, parec 录默认输出判响度, 有声不锁不灭)
                         ├─ theme.sh auto (日出日落 daemon: 配色二值翻转 + 亮度渐变插值)
                         ├─ wallpaper.sh -r (xwallpaperd 常驻 + bash 随机轮换 daemon)
                         ├─ dwm-status.sh (daemon 采集 + refresh 经 xsetroot -name 推状态栏)
                         ├─ dwm-tray.py (systray: 7 个 SNI item, 读同一批缓存)
                         └─ keyboard.sh / conky / autorandr --change
```

- **状态栏**：`dwm-status.sh → dwm-status-tools.sh → dwm-status-print.sh + utils/{weather,notify}.sh`，daemon（cpu/流量/天气/邮件/rss/mpd）+ 1s refresh；点击经 `dwm-statuscmd.sh` 分发到 `tools/*`。纯指示器（mail/rss/notify/proxy/screencast/mpd/docker）改由 `dwm-tray.py` 以 StatusNotifierItem 导出，经 snixembed 落到 XEMBED systray；图标用 `IconPixmap` 传原始像素（不落文件、不写 hicolor），未读数画成角标。
- **rofi**：`dwm-launcher.sh`（`is_portrait()` 选横/竖布局）→ `launchers/type-*` / `powermenu/type-*` / `module.sh` 子菜单；`quicklinks-mode.sh` 为 rofi script mode（`ROFI_RETV` 分派，favicon 后台分片并发缓存）。
- **主题**：`tools/theme.sh auto` 60s 轮询（短睡而非一次睡到切换点，挂起唤醒 ≤60s 纠正；i3lock 期间阻塞）。翻转只切配色并后台 hook `wallpaper.sh --theme` 跟随换壁纸；亮度由每轮 `apply_transition_brightness()` 按 `dawn/dusk_minutes + transition_anchor(after/center/before)` 插值。`set_gtk_theme()` 走 GTK 主题名 + gsettings portal 双通道（Firefox 亮暗靠 portal，见 AGENTS.md 已知问题）。
- **壁纸**：渲染层统一 `xwallpaper`（client+daemon IPC，`xwallpaperd` 常驻；图片/视频/网页 → `--image/--video/--web`，`-g --name` 窗口）。状态按 name 持久化（monitor 用 xrandr 名、组用 `grp_<组名>`、全屏用 `Screen`；`--state` 查询，`clear --keep + restore` 做互斥回退），脚本侧不再存 latest 文件。同名 set 即 reload，只清互斥窗口不清自身。
- **锁屏/DPMS**：单一空闲权威 = X 屏保计时（`xset s 600 0` + `xset s noblank`）+ `xss-lock`（顺带接管 logind `lock-session` 与挂起前锁屏）。`screen.sh` 有音频时周期性 `xset s reset` 抑制（不拆计时器，解除后从 0 重新计时）；`lock.sh` 只在锁屏期间武装 DPMS（`xset dpms 30 30 30`，解锁归零），灭屏与空闲计时不互相覆盖；静音走 pulse 层逐个 sink（`amixer Master` 只覆盖单张声卡，锁屏时实际 sink 可能是 Fosi USB DAC / HDMI / `easyeffects_sink`）。视频壁纸持续 present 会触发 amdgpu 驱动 unblank，需 `STOP xwallpaperd` 双保险（X 层 `xset q` 标志 stale，不可信）。

## 字体

- rofi 中的字体配置为 `JetBrains Mono Nerd Font` 以及 `Iosevka Nerd Font`，两个字体均可在 Arch 源中安装：`ttf-jetbrains-mono-nerd` 和 `ttf-iosevka-nerd`
- 中文字体：`noto-fonts-cjk`（+ AUR 的 `noto-fonts-cjk-fontconfig` 可选）
- 以及 `rofi/fonts` 中的字体，copy 到 `${XDG_DATA_HOME:-~/.local/share}/fonts/` 中
- 以上字体包安装、`rofi/fonts` 复制与 `fc-cache -f` 刷新由 `prepare.sh` 完成

## 依赖

> 外部依赖由 `prepare.sh` 统一检查/安装：官方源包缺失时 `pacman -S`；源码构建依赖 `i3lock-color`（GitHub `BYT0723/i3lock-color` fork，命令 `i3lock`）、`xwallpaper`、`snixembed`、`dwm` 需自行编译放入 PATH，脚本只检查命令存在。可选依赖缺失时对应功能/托盘项跳过或降级。

### T1 — Arch base (系统自带)

`bash` `awk` `sed` `grep` `find` `sort` `cut` `tr` `date` `sleep` `pgrep` `pkill` `cat` `echo` `printf` `md5sum` `timeout` `flock` `uuidgen` `systemctl` (`procps-ng`/`util-linux`/`coreutils`/`systemd`; `prepare.sh` 也会检查缺失的 `procps-ng`)

### T2 — 官方源 (`prepare.sh` 默认安装)

| 包名 | 用途 | 使用位置 |
| ---- | ---- | -------- |
| `bc` | 亮度百分比计算 | tools/brightness.sh |
| `curl` | HTTP API / 下载 | dwm-status-tools.sh / utils/{weather,vpsbandwidth}.sh / tools/theme.sh / yt-dlp.sh |
| `rofi` | 应用启动器 / dmenu | dwm-launcher.sh / rofi/scripts/* / powermenu |
| `kitty` | 默认终端模拟器 | dwm-launcher.sh / dwm-statuscmd.sh / wallpaper.sh / media-transform.sh (yazi 选择器) |
| `dunst` `libnotify` | 通知守护进程 / `notify-send` | 全部脚本 (system-notify) / notification.sh |
| `jq` | JSON 解析 | dwm-status-tools.sh / weather.sh / screencast.sh / theme.sh / wallpaper.sh / sing-box.sh / media-scraping.sh / notification.sh / quicklinks-mode.sh |
| `file` | MIME / 文件类型校验 | quicklinks-mode.sh (favicon 下载校验) / mpd.sh（封面校验） |
| `acpi` | 电池状态 | dwm-status-tools.sh / dwm-statuscmd.sh |
| `alsa-utils` | 音量控制 (`amixer`) | volume.sh / dwm-status-tools.sh |
| `libpulse` | PulseAudio 工具 (`pactl`/`parec`) | lock.sh (按 sink 静音) / screen.sh (音频检测) / tools/screencast.sh |
| `brightnessctl` | 笔记本内屏背光 (eDP) | brightness.sh / monitor-brightness.sh / theme.sh |
| `ddcutil` | 外接显示器 DDC 亮度 (`setvcp 10`) | monitor-brightness.sh / theme.sh（过渡插值每轮调用） |
| `xorg-setxkbmap` (`setxkbmap`) | 键盘布局 | keyboard.sh / autostart.sh |
| `xorg-xset` (`xset`) | 屏保 / DPMS / 键盘速率 | screen.sh / lock.sh / keyboard.sh |
| `xorg-xsetroot` (`xsetroot`) | 状态栏文本写入 (`-name`) | dwm-status.sh / dwm-status-tools.sh |
| `xorg-xrdb` (`xrdb`) | 主题调色板加载 / dwm 重读 | tools/theme.sh / dwm SIGUSR1 重载 |
| `xorg-xrandr` (`xrandr`) | 多显示器布局 / 亮度接口探测 | monitor-conf.sh / wallpaper.sh / screencast.sh / utils/monitor.sh |
| `xdotool` | X11 自动化 | screenshot.sh / screencast.sh / utils/monitor.sh / dwm-launcher.sh |
| `wmctrl` | rofi 窗口切换 (`window-command`) | rofi/config.rasi |
| `xss-lock` | 空闲/挂起锁屏事件源 (MIT-SCREEN-SAVER + logind) | screen.sh |
| `picom` | 窗口合成器 | autostart.sh |
| `xsettingsd` | XSETTINGS 广播 (GTK 主题/字体/光标) | autostart.sh / theme.sh (set_gtk_theme) |
| `dconf` `glib2` (`gsettings`) | gsettings (portal color-scheme / 光标 / 图标主题) | theme.sh (Firefox content 亮暗跟随) |
| `autorandr` | 开机显示器布局自动应用（autostart 有命令才调用） | autostart.sh |
| `archlinux-wallpaper` | 锁屏壁纸源 (`/usr/share/backgrounds/archlinux/`) | tools/lock.sh |
| `flameshot` | 截图 | tools/screenshot.sh |
| `xclip` | 剪贴板 | tools/screenshot.sh / color-picker.sh / media-transform.sh / yt-dlp-wrapper.sh / quicklinks-mode.sh |
| `imagemagick` (`magick`) | 图片镜像/旋转 / OCR 预处理 | tools/media-transform.sh / tools/ocr.sh |
| `nsxiv` | 截图预览 / 图片查看 | tools/screenshot.sh |
| `xcolor` | 屏幕取色 | tools/color-picker.sh / module.sh |
| `ffmpeg` (`ffmpeg`/`ffprobe`) | 屏幕录制 / 视频处理 / 壁纸旋转检测 | tools/screencast.sh / yt-dlp.sh / wallpaper-lib.sh / screen.sh |
| `slop` | 区域选择 | tools/screencast.sh |
| `mpv` | 视频壁纸旋转预览 / 随机播放 | wallpaper-lib.sh (preview_rotation) / random_file.sh |
| `yad`（`zenity` 可选回退） | 表单/对话框/滑块 | utils/form.sh (quicklinks 表单录入, yad 优先)；theme.sh 亮度滑块；mpd.sh 音量滑块 |
| `rofi-emoji` | Emoji 选择器 | rofi/scripts/emoji.sh |
| `gettext` (`envsubst`) | 路径变量展开 | wallpaper-lib.sh (expand_path) |
| `sqlite` (`sqlite3`) | Firefox 历史/书签查询、Cookie 读取 | quicklinks-mode.sh / utils/vpsbandwidth.sh |
| `xdg-utils` (`xdg-open`/`xdg-mime`/`xdg-settings`) | 打开链接/文件、查询默认应用 | 多个脚本 / quicklinks-mode.sh / rofi/scripts/qrcode.sh |
| `xdg-dbus-proxy` | osdlyrics MPRIS2 过滤代理 | rofi/scripts/mpd.sh |
| `python` `python-gobject` `python-cairo` `gtk3` `librsvg` | `dwm-tray.py` 运行时 (PyGObject / Gio / GLib / Gtk3 / GdkPixbuf / Pango / PangoCairo / Rsvg / Cairo) | dwm-tray.py / autostart.sh |
| `ttf-jetbrains-mono-nerd` `ttf-iosevka-nerd` `noto-fonts-cjk` `fontconfig` | rofi 字体 / 中文显示 / 字体缓存 | rofi 配置 / `prepare.sh` (§字体) |

### T3 — 源码构建 (不在官方源)

| 依赖 | 来源 | 使用位置 |
| ---- | ---- | -------- |
| `i3lock-color` (`i3lock`) | GitHub `BYT0723/i3lock-color` 源码构建（二改 fork） | tools/lock.sh (锁屏)；`prepare.sh` 仅检查 `i3lock` 命令存在，不安装官方 `i3lock`/AUR |
| `xwallpaper` (`xwallpaperd`) | 自定义源码构建，放入 PATH | 壁纸渲染 (client+daemon IPC)：wallpaper-lib.sh / wallpaper-render.sh / autostart.sh；`prepare.sh` 检测命令存在 |
| `snixembed` | 自定义源码构建，放入 PATH | SNI → XEmbed 托盘桥：autostart.sh / theme.sh / dwm-tray.py；`prepare.sh` 检测命令存在 |
| `dwm` | 自定义源码构建（需实现 SIGUSR1 主题重载，见 `tests/usr1-reload-check.sh`） | 窗口管理器 / 状态托盘 / 主题重载；`prepare.sh` 检测命令存在 |

> `prepare.sh` 只检测上述命令是否在 PATH，不负责源码构建与安装。`noto-fonts-cjk-fontconfig` 为可选 AUR 字体别名包（非必须）。

### T4 — 可选 (缺失时对应功能/托盘项跳过或降级)

| 功能 | 可选包/命令 |
| ---- | ----------- |
| 托盘 / 自启动组件 | `polkit-gnome` (`polkit-gnome-authentication-agent-1`)、`batsignal`、`mate-power-manager`、`network-manager-applet` (`nm-applet`)、`blueman` (`blueman-applet`)、`pasystray`、`udiskie`、`fcitx5`、`easyeffects`、`conky` |
| 音乐 | `mpd`、`mpc`、`mpdris2-rs`、`osdlyrics` |
| 网络 / 代理 | `networkmanager` (`nmcli`)、`sing-box`、`dae` |
| 文件 / 媒体 / 投屏 | `yazi`、`yt-dlp`、`scrcpy`、`android-tools` (`adb`)、`docker`、`docker-compose`、`newsboat`、`ccal`、`st`、`rsync` |
| 剪贴板 / 输入辅助 | `xsel`、`wl-clipboard` (`wl-paste`)、`xorg-xev` (`xev`)、`zenity` (yad 回退)、`xf86-input-synaptics` (`synclient`)、`wireless-tools` (`iwgetid`) |
| 面板/状态栏附加 | `kvantum` (`kvantummanager`)、`htop`、`btop`、`speedtest`、`rmpc`、`ncpamixer`、`lazydocker`、`kitten`、`lolcat`、`cowsay`、`boxes` |
| 二维码 / OCR | `qrencode`、`zbar` (`zbarimg`)、`tesseract` (+ `tesseract-data-chi_sim`/`tesseract-data-eng`)、`rapidocr_onnxruntime` (`uv tool install rapidocr-onnxruntime`)、`maim` |
| 安全扫描 / 快照 | `clamav` (`clamscan`/`freshclam`，`tools/security-scan.sh install` 配 systemd timer)、`libcap` (`getcap`)、`snapper` |
| Steam 工坊 | `steamcmd`、`aurelia` |
| 键盘音效 | `mechsim`、`unzip`、`curl`、`yad`、`pkexec` (polkit agent) |
---

## 脚本列表

### 核心

| 脚本 | 功能 | 依赖 |
| ---- | ---- | ---- |
| `autostart.sh` | DWM 启动入口 | picom / xsettingsd / dunst / xwallpaper / conky |
| `prepare.sh` | 检查/安装外部依赖并复制自带字体 | pacman / sudo / install / fc-cache / dwm / xwallpaper / snixembed / i3lock |
| `dwm-launcher.sh` | 快捷键分发 → rofi 菜单 | rofi / kitty / utils/monitor.sh |
| `dwm-status.sh` | 状态栏刷新器 (daemon+refresh) | (sources dwm-status-tools.sh) |
| `dwm-status-tools.sh` | 状态栏数据源 + 守护进程 | acpi / alsa-utils / jq / mpc / curl |
| `dwm-status-print.sh` | 状态栏各模块渲染函数 | (sourced by dwm-status-tools.sh) |
| `dwm-statuscmd.sh` | 状态栏点击事件处理 | libnotify / kitty / tools/* |
| `dwm-layoutmenu.sh` | DWM 布局选择器 | rofi / lib-module.sh |

### tools/

| 脚本 | 功能 | 依赖 |
| ---- | ---- | ---- |
| `lock.sh` | i3lock-color 锁屏 + suspend 分发 (锁屏期 DPMS + 全 sink 静音) | i3lock-color / xset / pactl / mpc |
| `screen.sh` | 空闲锁屏/灭屏链路 (xss-lock, 有音频抑制) | xss-lock / xset / parec / ffmpeg / pactl |
| `wallpaper.sh` | 壁纸引擎 (随机/选择/daemon/跟随主题) | xwallpaper / ffprobe / mpv(旋转预览) / yazi |
| `wallpaper-lib.sh` | 壁纸配置/组管理/渲染接口 | xwallpaper / jq / ffprobe / envsubst |
| `wallpaper-render.sh` | xwallpaper 渲染层 (screen/monitor/group) | xwallpaper |
| `monitor-brightness.sh` | 单屏亮度读写（eDP=brightnessctl，外接屏=ddcutil；DP aux 回退+bus 文件缓存） | brightnessctl / ddcutil / xrandr |
| `screenshot.sh` | 截图 (区域/全屏/窗口/定时) | flameshot / xclip / nsxiv / xdotool |
| `screencast.sh` | 屏幕录制 (含虚拟音频设备) | ffmpeg / slop / pactl / jq / xdotool |
| `brightness.sh` | 屏幕背光控制 | brightnessctl（经 monitor-brightness.sh 分发） |
| `volume.sh` | 音量控制 | amixer |
| `keyboard.sh` | 键盘布局 / 速率 | setxkbmap / xset |
| `monitor-conf.sh` | 多显示器布局 | xrandr |
| `touchpad.sh` | 触控板开关 | synclient (xf86-input-synaptics) |
| `calendar.sh` | 公历/农历日历 | cal / ccal / st |
| `clock.sh` | cron 闹钟通知 | libnotify |
| `random_file.sh` | mpv 随机播放 (含近期加权) | mpv |
| `sddm.sh` | SDDM 主题管理 | sddm |
| `theme.sh` | 亮/暗主题切换 + 日出日落自动切换（含亮度渐变） | xrdb / xsettingsd / gsettings / dunstctl / curl / jq / monitor-brightness.sh |
| `yt-dlp.sh` | yt-dlp 音视频下载 + opus 转码 | yt-dlp / ffmpeg / ffprobe |
| `color-picker.sh` | 屏幕取色 (复制到剪贴板) | xcolor / xclip |
| `media-transform.sh` | 图片方向修正 (水平/垂直镜像、顺时针旋转 90°/180°/270°；文件/剪贴板输入，默认另存) | magick / xclip / yazi(yad) |
| `clear-cache.sh` | 清理 ~/.cache 过期文件 | find |

### utils/ (被其他脚本 source)

| 脚本 | 提供的函数 |
| ---- | ---------- |
| `notify.sh` | `system-notify()` / `info-notify()` / `tool-notify()` — 统一通知接口 (按需进 dunst history) |
| `monitor.sh` | `get_monitor_info()` / `get_current_monitor()` / `is_portrait()` |
| `weather.sh` | `ipinfo-openMeteo()` / `weather-forecast()` — 天气 API (WMO 映射/预报/告警) |
| `form.sh` | `form_show()` — yad/zenity 通用表单 (quicklinks 录入) |
| `url.sh` | `is_url()` / `valid_url()` — URL 判断/校验 |
| `string.sh` | `trim_str()` — 字符串工具 |

> 死代码: `utils/print.sh` (number2icon), `utils/shell-lib.sh` (echo_note 等) 已无调用方。

### rofi/scripts/

| 脚本 | 功能 | 依赖 |
| ---- | ---- | ---- |
| `launcher_t1~t7` | 应用启动器 (combi 模式; t1/t3 挂载 quicklinks) | rofi / quicklinks-mode.sh |
| `launcher` | 应用启动器 (combi + quicklinks/calc/emoji; 首参 `<type>-<style>` 指定外观, 缺失/非法回退 type-2/style-1) | rofi / quicklinks-mode.sh |
| `powermenu_t1~t6` | 电源菜单 (关机/重启/锁屏/挂起/注销) | rofi / tools/lock.sh |
| `module.sh` | 系统模块管理 (picom/网络/蓝牙/主题/壁纸/...) | rofi / nmcli / bluetoothctl / tools/* |
| `lib-module.sh` | rofi 模块菜单框架 (parse/loop/confirm) | rofi / util.sh |
| `util.sh` | icon / 配置读写工具 | jq |
| `mpd.sh` | MPD 音乐控制器（封面缓存 / 四态播放模式 / 音量滑块 / OSD+桌面歌词） | mpd / mpc / yad / osdlyrics |
| `screenshot.sh` | 截图菜单 | tools/screenshot.sh |
| `screencast.sh` | 录屏菜单 (含录制中状态/静音开关) | tools/screencast.sh |
| `emoji.sh` | emoji 选择器 | rofi-emoji |
| `theme.sh` | 主题控制菜单 (light/dark/auto/偏移量/亮度滑块/过渡锚点) | tools/theme.sh |
| `wallpaper.sh` | 壁纸配置 UI (monitor/组/随机参数/深色目录) | tools/wallpaper-lib.sh |
| `notification.sh` | dunst 通知历史 | dunst / jq |
| `dunst-menu.sh` | dunst 通知 action 选择菜单 (dmenu 实现, type-2/style-2, 显示 label + key) | rofi |
| `sddm.sh` | SDDM 主题管理 UI | tools/sddm.sh |
| `media-scraping.sh` | 媒体刮削 docker 服务启停 | docker / jq |
| `quicklinks-mode.sh` | 书签/搜索引擎 (rofi script mode) | jq / curl / file / utils/form.sh / yad |
| `scrcpy.sh` | Android 投屏 (有/无线连接) | scrcpy / android-tools |
| `sing-box.sh` | 代理切换 (Clash API) | sing-box / curl / jq |
| `yt-dlp-wrapper.sh` | yt-dlp 下载 UI (音频/视频/-F) | yt-dlp / tools/yt-dlp.sh |
| `media-transform.sh` | 图片方向修正菜单 (镜像、顺时针旋转 90°/180°/270°；剪贴板含图片时才选 Clipboard/Image file…，否则直接文件选择；成功后通知并打开输出图片) | tools/media-transform.sh / magick / xclip / yazi (kitty 启动，yad 回退) / xdg-open |
| `mechsim.sh` | 键盘音效菜单 (toggle / volume yad 滑块确认后单次写入 / select-pack / install 支持 mechvibes:// 链接下载或本地 zip，pkexec 提权 / remove) | mechsim / yad / yazi (kitty 启动，yad 回退) / curl / pkexec |

### rofi/ (主题)

| 目录 | 说明 |
| ---- | ---- |
| `launchers/` | 启动器主题 (type-1~7, 各 style) |
| `powermenu/` | 电源菜单主题 (type-1~6) |
| `applets/` | 模块菜单主题 (type-1~5 + shared) |
| `colors/` | 配色主题 |
| `config.rasi` | 全局配置 |

---

## 配置文件

运行时配置都在 `~/.config/dwm/`，各字段语义与默认值见 [AGENTS.md §配置文件](./AGENTS.md#配置文件)：

| 文件 | 内容 |
| ---- | ---- |
| `quicklinks.json` | 书签 `links[]` + 搜索引擎 `searcher[]` |
| `wallpaper.json` | 每屏/组参数（目录、随机类型与深度、`video-render{volume,fps}`）+ `groups` |
| `theme.json` | 亮暗主题、自动切换（日出日落偏移、过渡分钟数、锚点）、光标、DPI、每屏端点亮度 |
| `colorschemes/` | `theme.json` 的 `light/dark.colorscheme` 引用的配色方案（`color0`–`color15` + `background`/`foreground`/`cursor`/`reverse_cursor`，写入 xrdb 为 `palette.<key>`） |

状态文件由脚本自动维护，不是配置：`~/.local/state/dwm/`（`current-theme`、`cache/sun-times`、`wallpaper-last.json`）、`~/.local/state/xwallpaper/state`（壁纸持久化，`keep` 区分当前/last）、`~/.xsettingsd`（XSETTINGS 广播）。

## 测试

```bash
bash tests/prepare_test.sh                      # prepare.sh: 缺包检查/安装清单/自定义依赖 (i3lock等)/字体复制
bash tests/theme_test.sh                        # auto daemon：挂起纠正 / 锁屏阻塞 / 缓存缺失短重试
bash tests/theme-brightness_test.sh             # 亮度插值纯函数 + apply_transition_brightness 集成
bash tests/monitor-brightness_test.sh           # DDC bus 解析（含 DP Invalid 回退）+ DDC 滑块防积压
bash tests/rofi-theme-monitor-brightness_test.sh # yad 滑块 FIFO：OK 保存硬件实测值 / 取消恢复
bash tests/mpd-cover_test.sh                    # readpicture 分块拉取（-q0 + skip_bytes, 4.1s→~50ms）
bash tests/mpd-menu-controls_test.sh            # 四态播放模式序列 / 音量滑块实时+回滚
bash tests/mpd-osd_test.sh                      # OSD+桌面歌词开关 / 冷启动顺序 / Firefox 抢占
bash tests/quicklinks-mode_test.sh
bash tests/wallpaper-render_test.sh
bash tests/wallpaper-theme_test.sh
bash tests/lib-module_test.sh
bash tests/autostart_test.sh
bash tests/screen-lock_test.sh                  # 锁屏链路: 单一权威 / 抑制即 reset / DPMS 只在锁屏期
bash tests/lock-mute_test.sh                    # 锁屏静音: 快照时机 / 全 sink 静音 / 只还原本次改过的（含 SIGTERM 兜底）
bash tests/status-interval-daemon_test.sh       # interval daemon: 热重启同 interval 内不重复请求（VPS/天气限流）
bash tests/notify_test.sh                       # 通知分类: low/info 不进 dunst history, 结果/错误保留
bash tests/media-transform_test.sh              # 图片翻转/旋转 CLI: 像素/命名/原子输出/剪贴板
bash tests/rofi-media-transform_test.sh         # rofi 菜单: 剪贴板探测/输入来源/文件选择回退/取消/通知/成功后打开
bash tests/rofi-mechsim_test.sh                 # 键盘音效菜单: 5 入口/yad 音量滑块单次写入/音效包切换/mechvibes 链接下载 pkexec 安装/删除失败通知
```

上面是常用用例，完整列表 `ls tests/*_test.sh`。

测试统一 mock `xrandr/brightnessctl/ddcutil/date/sleep/pgrep` 等外部命令（无显示环境下真 `xrandr` 可能枚举幽灵 monitor 导致 hang），`THEME_LOCK` 指向临时路径防与 live daemon 争 flock 锁。详见 AGENTS.md §已知问题。

> Tips
>
> - `i3lock-color` 是 GitHub `BYT0723/i3lock-color` fork 的源码构建依赖（命令 `i3lock`，不走 AUR），需要配合 `archlinux-wallpaper` (官方源) 提供锁屏壁纸源 (`/usr/share/backgrounds/archlinux/`)；`prepare.sh` 会安装 `archlinux-wallpaper` 并检查 `i3lock` 命令。
> - `i3lock-color`、`xwallpaper`、`snixembed`、`dwm` 是自定义源码构建依赖（非 pacman 包），仓库不包含构建脚本；`prepare.sh` 只检查它们是否在 PATH。
> - 截图使用 flameshot (`tools/screenshot.sh`)，预览查看器为 nsxiv。
> - 常见坑（rofi script mode 属性分隔、锁屏 standby 后亮屏、主题/壁纸闪烁等）的根因与修法见 [AGENTS.md §已知问题](./AGENTS.md#已知问题)。

## Firefox hide tab button

```css
#TabsToolbar {
  #alltabs-button {
    display: none !important;
  }
}
```
