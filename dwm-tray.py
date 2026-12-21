#!/usr/bin/env python3
"""dwm 状态托盘 — StatusNotifierItem 客户端 (snixembed 负责转成 XEmbed)。

为什么不是 yad: yad 的 `icon:` 只认图标主题名, 想换图只能把 PNG 写进 hicolor
再刷图标缓存。这里走标准 SNI: 图标以 IconPixmap 原始像素传输, 不落文件、不碰
任何主题目录; 右键菜单用 snixembed 的 ContextMenu 回调弹进程内 GtkMenu。

两个必须遵守的约束 (实测):
  - snixembed 的 watcher 按 bus name 去重 → 一个连接只承载一个 item,
    7 个图标 = 7 条连接;
  - item 的 `Id` 会被 snixembed 用作 XEMBED 窗口的 class (dwm 的
    `_DWM_SYSTRAY_CLASS`), 所以 Id 必须是 `dwm-tray-<key>`, 与 dwm
    config.h 的 tray_order/tray_inline 对齐。
snixembed 重启 (切主题) 后要重新 RegisterStatusNotifierItem, 见 watcher 监听。

被 source 时不启动 (便于单测): `dwm_tray.` 前缀的纯函数都可单独调用。
"""

import html
import math
import os
import signal
import subprocess
import sys
import fcntl

import gi

gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
gi.require_version("GdkPixbuf", "2.0")
gi.require_version("Pango", "1.0")
gi.require_version("PangoCairo", "1.0")
gi.require_version("Rsvg", "2.0")
gi.require_version("GLibUnix", "2.0")
from gi.repository import Gio, GLib, GLibUnix, Gtk, Gdk, GdkPixbuf, Pango, PangoCairo, Rsvg
import cairo

HERE = os.path.dirname(os.path.realpath(__file__))
CACHE_DIR = os.environ.get("DWM_TRAY_CACHE_DIR", "/tmp/dwm-status")
SCREENCAST_PID_PATH = os.environ.get("DWM_TRAY_SCREENCAST_PID", "/tmp/screencaster_pid")
LOCK_PATH = os.environ.get("DWM_TRAY_LOCK", "/tmp/dwm-status/tray.lock")
ICON_SIZE = int(os.environ.get("DWM_TRAY_ICON_SIZE", "23"))
BLINK_ENABLED = False  # 未读图标闪烁开关
STATUSCMD = os.path.join(HERE, "dwm-statuscmd.sh")

# 右键按下期间, 收到 ButtonPress 的 snixembed 持有指针的隐式 grab; 此时在本
# 进程弹 GtkMenu, GTK 抢不到 grab 会立刻把菜单收掉 —— 真人右键 (按住 >50ms)
# 表现为"没反应", 而 xdotool 那种瞬时 press+release 反而能弹出来。点击事件只
# 发给 snixembed, 这里收不到 ButtonRelease, 只能轮询 Gdk 的按键掩码, 等松手
# 后再弹; 超过上限 (按键状态异常) 直接尝试一次。
POPUP_POLL_MS = 20
POPUP_GIVEUP_MS = 2000
BUTTON_MASK = (Gdk.ModifierType.BUTTON1_MASK | Gdk.ModifierType.BUTTON2_MASK |
               Gdk.ModifierType.BUTTON3_MASK | Gdk.ModifierType.BUTTON4_MASK |
               Gdk.ModifierType.BUTTON5_MASK)

IFACE = "org.kde.StatusNotifierItem"
PATH = "/StatusNotifierItem"
WATCHER_NAME = "org.kde.StatusNotifierWatcher"
WATCHER_PATH = "/StatusNotifierWatcher"

SNI_XML = """
<node>
  <interface name="org.kde.StatusNotifierItem">
    <property name="Category" type="s" access="read"/>
    <property name="Id" type="s" access="read"/>
    <property name="Title" type="s" access="read"/>
    <property name="Status" type="s" access="read"/>
    <property name="IconName" type="s" access="read"/>
    <property name="IconThemePath" type="s" access="read"/>
    <property name="IconPixmap" type="a(iiay)" access="read"/>
    <property name="ToolTip" type="(sa(iiay)ss)" access="read"/>
    <signal name="NewIcon"/>
    <signal name="NewToolTip"/>
    <signal name="NewTitle"/>
    <signal name="NewStatus"/>
    <method name="Activate"><arg type="i" direction="in"/><arg type="i" direction="in"/></method>
    <method name="SecondaryActivate"><arg type="i" direction="in"/><arg type="i" direction="in"/></method>
    <method name="ContextMenu"><arg type="i" direction="in"/><arg type="i" direction="in"/></method>
    <method name="Scroll"><arg type="i" direction="in"/><arg type="s" direction="in"/></method>
  </interface>
</node>"""

# 与 status-ids.sh 的 ST_* 一致 (点击/菜单第一个参数)
ST = {"mail": 12, "rss": 13, "notify": 15, "proxy": 14,
      "screencast": 16, "mpd": 10, "docker": 17}
ACT = {"left": 1, "middle": 2, "right": 3, "scroll-up": 4, "scroll-down": 5}

# 与旧 dwm-tray.sh 的 tray_menu 声明一致 (动作码同 dwm-statuscmd.sh)
MENUS = {
    "mail": [("Open Thunderbird", "left"), ("Aerc", "right")],
    "rss": [("Notify", "left"), ("Reader", "right")],
    "notify": [("Pop all", "left"), ("Notification center", "right")],
    "proxy": [("Proxy menu", "left"), ("Runtime status", "right")],
    "proxy:sing-box": [("Node selection", "left"), ("Web UI", "right")],
    "screencast": [("Screencast menu", "left"), ("Stop recording", "right")],
    "mpd": [("Open MPD", "left"), ("Volume +", "scroll-up"),
            ("Volume -", "scroll-down"), ("Stop MPD", "middle"), ("rmpc", "right")],
    "docker": [("Container list", "left"), ("Monitor", "right")],
}

ICON_SPECS = {
    "mail": {"kind": "theme", "names": ["mail-unread", "mail-message-new"], "hint": 22, "raw": False},
    "rss": {"kind": "theme", "names": ["application-rss+xml", "feed-subscribe", "internet-feed"],
            "hint": 16, "raw": False},
    "notify": {"kind": "theme", "names": ["notifications", "preferences-system-notifications",
                                          "notification-active"], "hint": 22, "raw": False},
    "screencast": {"kind": "theme", "names": ["media-record", "camera-video"], "hint": 16, "raw": False},
    "mpd": {"kind": "glyph", "text": "\uf001", "raw": False},
    "docker": {"kind": "file", "path": os.path.join(HERE, "assets", "docker-symbolic.svg"), "raw": False},
    "proxy:dae": {"kind": "file", "path": os.path.join(HERE, "assets", "dae.svg"), "raw": True},
    "proxy:sing-box": {"kind": "file", "path": os.path.join(HERE, "assets", "sing-box.svg"), "raw": True},
}

# dwm-status-tools.sh 的缺省色 (无 xrdb 时兜底)
DEFAULT_COLORS = {
    "black": "#1e222a", "yellow": "#ffff00", "green": "#7eca9c", "white": "#abb2bf",
    "blue": "#7aa2f7", "cyan": "#7dcfff", "red": "#d47d85",
}


# ---- 纯逻辑 (可单测, 不需要 display) ----

def read_unread(path):
    """未读缓存 → int; 缺失/脏值返回 None。"""
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            raw = f.read().strip()
    except OSError:
        return None
    return int(raw) if raw.isdigit() else None


def badge_text(n):
    """1..99 原数, >99 → 99+, 0/None → 空 (不画角标)。"""
    if not n or n <= 0:
        return ""
    return "99+" if n > 99 else str(n)


def blink_payload(payload, on, bg):
    """闪烁相位: on=False 时整图标染成栏底色并隐藏角标 → 视觉消失。"""
    if not BLINK_ENABLED or on or not payload.get("blink"):
        return payload
    return dict(payload, color=bg, badge="")


def read_kv(path):
    """`k=v` 每行 → dict; 文件缺失返回 None (区分“确认没有”与“没数据”)。"""
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            lines = f.readlines()
    except OSError:
        return None
    out = {}
    for line in lines:
        k, _, v = line.strip().partition("=")
        if k:
            out[k] = v
    return out


def parse_mpd(raw):
    """`song|state` → (song, state)。"""
    song, _, state = raw.partition("|")
    return song.strip(), state.strip()


def parse_docker(raw):
    """`running total unhealthy restarting` → 4 元组; 脏值返回 None。"""
    parts = raw.split()
    if len(parts) < 4 or not all(p.isdigit() for p in parts[:4]):
        return None
    return tuple(int(p) for p in parts[:4])


def pixmap_variant(pb):
    """GdkPixbuf → SNI IconPixmap `a(iiay)` (ARGB32, 网络字节序)。"""
    w, h = pb.get_width(), pb.get_height()
    nch = pb.get_n_channels()
    stride = pb.get_rowstride()
    src = pb.get_pixels()
    out = bytearray(w * h * 4)
    i = 0
    for y in range(h):
        row = y * stride
        for x in range(w):
            o = row + x * nch
            out[i] = src[o + 3]      # A
            out[i + 1] = src[o]      # R
            out[i + 2] = src[o + 1]  # G
            out[i + 3] = src[o + 2]  # B
            i += 4
    return GLib.Variant("a(iiay)", [(w, h, bytes(out))])


def menu_definitions():
    return MENUS


ANSI_COLOR_NAMES = ("black", "red", "green", "yellow", "blue", "magenta",
                    "cyan", "white")


def load_colors(query=None):
    """xrdb 的 palette.color0..7 → ANSI 调色板 (缺失回退 DEFAULT_COLORS)。"""
    if query is None:
        try:
            query = subprocess.run(["xrdb", "-query"], capture_output=True,
                                   text=True, timeout=2).stdout
        except (OSError, subprocess.SubprocessError):
            query = ""
    raw = {}
    for line in query.splitlines():
        key, sep, val = line.partition(":")
        if sep:
            raw[key.strip()] = val.strip()
    colors = dict(DEFAULT_COLORS)
    for i, name in enumerate(ANSI_COLOR_NAMES):
        val = raw.get(f"palette.color{i}")
        if val:
            colors[name] = val
    return colors


def _pgrep(name):
    try:
        return subprocess.run(["pgrep", "-x", name], capture_output=True,
                              timeout=1).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def _pid_alive(pid):
    try:
        os.kill(pid, 0)
    except OSError:
        return False
    return True


def _button_held():
    """指针仍有按键按下 (跨进程的隐式 grab 尚未释放)。取不到状态按未按下处理。"""
    try:
        pointer = Gdk.Display.get_default().get_default_seat().get_pointer()
        _window, _x, _y, mask = Gdk.get_default_root_window().get_device_position(pointer)
    except (AttributeError, TypeError):
        return False
    return bool(mask & BUTTON_MASK)


def compute(key, colors):
    """读取缓存 → 该指示器的完整展示状态 (纯数据, 便于比较/单测)。"""
    yellow, white = colors["yellow"], colors["white"]

    if key == "mail":
        n = read_unread(os.path.join(CACHE_DIR, "mail-unread"))
        return dict(visible=bool(n), color=yellow, menu="mail", icon=ICON_SPECS["mail"],
                    badge=badge_text(n), blink=bool(n),
                    tooltip=html.escape(f"Mail: {n} unread" if n else "Mail: no unread", quote=False))

    if key == "rss":
        n = read_unread(os.path.join(CACHE_DIR, "rss-unread"))
        return dict(visible=bool(n), color=yellow, menu="rss", icon=ICON_SPECS["rss"],
                    badge=badge_text(n), blink=bool(n),
                    tooltip=html.escape(f"RSS: {n} unread" if n else "RSS: no unread", quote=False))

    if key == "notify":
        n = _dunst_count()
        return dict(visible=bool(n), color=yellow, menu="notify", icon=ICON_SPECS["notify"],
                    badge=badge_text(n), blink=bool(n),
                    tooltip=html.escape(f"Notifications: {n or 0}", quote=False))

    if key == "proxy":
        state = read_kv(os.path.join(CACHE_DIR, "proxy-state"))
        if state is None:
            # 缓存未建立 (daemon 未起) → 回退进程探测
            if _pgrep("dae"):
                return dict(visible=True, color=white, menu="proxy",
                            icon=ICON_SPECS["proxy:dae"], badge="", tooltip="proxy: running")
            if _pgrep("sing-box"):
                return dict(visible=True, color=white, menu="proxy:sing-box",
                            icon=ICON_SPECS["proxy:sing-box"], badge="", tooltip="proxy: running")
            return dict(visible=False, color=white, menu="proxy",
                        icon=ICON_SPECS["proxy:dae"], badge="", tooltip="proxy: not running")
        dae, sbox = state.get("dae", ""), state.get("sing-box", "")
        if dae == "suspended":
            return dict(visible=True, color=yellow, menu="proxy",
                        icon=ICON_SPECS["proxy:dae"], badge="", tooltip="dae: suspended")
        if dae in ("running", "unknown"):
            return dict(visible=True, color=white, menu="proxy",
                        icon=ICON_SPECS["proxy:dae"], badge="", tooltip=f"dae: {dae or 'unknown'}")
        if sbox == "running":
            return dict(visible=True, color=white, menu="proxy:sing-box",
                        icon=ICON_SPECS["proxy:sing-box"], badge="", tooltip="sing-box: running")
        return dict(visible=False, color=white, menu="proxy",
                    icon=ICON_SPECS["proxy:dae"], badge="", tooltip="proxy: not running")

    if key == "screencast":
        pid = read_unread(SCREENCAST_PID_PATH) or 0
        if pid and _pid_alive(pid):
            return dict(visible=True, color=colors["red"], menu="screencast",
                        icon=ICON_SPECS["screencast"], badge="",
                        tooltip=f"Recording (pid {pid})")
        return dict(visible=False, color=colors["red"], menu="screencast",
                    icon=ICON_SPECS["screencast"], badge="", tooltip="Recording")

    if key == "mpd":
        try:
            with open(os.path.join(CACHE_DIR, "mpd-status"), encoding="utf-8",
                      errors="replace") as f:
                raw = f.read()
        except OSError:
            return dict(visible=False, color=white, menu="mpd", icon=ICON_SPECS["mpd"],
                        badge="", tooltip="MPD: stopped")
        song, state = parse_mpd(raw)
        playing = state == "playing"
        tip = f"Playing: {song or 'unknown'}" if playing else \
            f"MPD: {state or 'paused'}" + (f": {song}" if song else "")
        return dict(visible=True, color=colors["blue"] if playing else white, menu="mpd",
                    icon=ICON_SPECS["mpd"], badge="",
                    tooltip=html.escape(tip, quote=False))

    if key == "docker":
        try:
            with open(os.path.join(CACHE_DIR, "docker-count"), encoding="utf-8",
                      errors="replace") as f:
                counts = parse_docker(f.read())
        except OSError:
            counts = None
        if counts is None:
            return dict(visible=False, color=white, menu="docker", icon=ICON_SPECS["docker"],
                        badge="", tooltip="Docker")
        running, total, unhealthy, restarting = counts
        color = white
        if running > 0:
            color = colors["blue"]
        if restarting > 0:
            color = yellow
        if unhealthy > 0:
            color = colors["red"]
        tip = f"Docker: {running}/{total} running"
        if unhealthy:
            tip += f", {unhealthy} unhealthy"
        if restarting:
            tip += f", {restarting} restarting"
        return dict(visible=True, color=color, menu="docker", icon=ICON_SPECS["docker"],
                    badge="", tooltip=tip)

    raise KeyError(key)


def _dunst_count():
    try:
        out = subprocess.run(["dunstctl", "count", "history"], capture_output=True,
                             text=True, timeout=1).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return None
    return int(out) if out.isdigit() else None


# ---- 图标渲染 (需要 Gtk 初始化: 主题查找) ----

def _theme_icon_path(names, hint):
    theme = Gtk.IconTheme.get_default()
    for name in names:
        for cand in (name, name + "-symbolic"):
            info = theme.lookup_icon(cand, hint, 0)
            if info and info.get_filename():
                return info.get_filename()
    return None


def _hex_rgb(color):
    c = color.lstrip("#")
    if len(c) != 6:
        return (1, 1, 1)
    return tuple(int(c[i:i + 2], 16) / 255 for i in (0, 2, 4))


def _paint_file(cr, path):
    """SVG 用 librsvg 直绘, 位图用 GdkPixbuf; 都按比例居中铺满 ICON_SIZE。"""
    if path.endswith(".svg"):
        handle = Rsvg.Handle.new_from_file(path)
        w = handle.props.width or ICON_SIZE
        h = handle.props.height or ICON_SIZE
        scale = min(ICON_SIZE / w, ICON_SIZE / h)
        cr.save()
        cr.translate((ICON_SIZE - w * scale) / 2, (ICON_SIZE - h * scale) / 2)
        cr.scale(scale, scale)
        handle.render_cairo(cr)
        cr.restore()
        return True
    pb = GdkPixbuf.Pixbuf.new_from_file_at_scale(path, ICON_SIZE, ICON_SIZE, True)
    Gdk.cairo_set_source_pixbuf(cr, pb, (ICON_SIZE - pb.get_width()) / 2,
                                (ICON_SIZE - pb.get_height()) / 2)
    cr.paint()
    return True


def _paint_glyph(cr, text, color):
    layout = PangoCairo.create_layout(cr)
    desc = Pango.FontDescription("CaskaydiaCove Nerd Font")
    desc.set_absolute_size(round(ICON_SIZE * 0.8) * Pango.SCALE)
    layout.set_font_description(desc)
    layout.set_text(text, -1)
    w, h = layout.get_pixel_size()
    cr.set_source_rgb(*_hex_rgb(color))
    cr.move_to((ICON_SIZE - w) / 2, (ICON_SIZE - h) / 2)
    PangoCairo.show_layout(cr, layout)


def _paint_badge(cr, text, bg, fg):
    ps = max(7, round(ICON_SIZE * 0.36))
    if len(text) >= 3:  # "99+" 在 23px 下要降一号才放得进
        ps = max(7, ps - 1)
    bh = max(10, round(ICON_SIZE * 0.52))
    layout = PangoCairo.create_layout(cr)
    desc = Pango.FontDescription("DejaVu Sans Bold")
    desc.set_absolute_size(ps * Pango.SCALE)
    layout.set_font_description(desc)
    layout.set_text(text, -1)
    tw, th = layout.get_pixel_size()
    bw = max(bh, tw + round(ICON_SIZE * 0.16))
    bw = min(bw, ICON_SIZE)
    x, y = ICON_SIZE - bw, 0
    r = bh / 2
    cr.set_source_rgb(*_hex_rgb(bg))
    cr.new_sub_path()
    cr.arc(x + bw - r, y + r, r, -math.pi / 2, math.pi / 2)
    cr.arc(x + r, y + r, r, math.pi / 2, 3 * math.pi / 2)
    cr.close_path()
    cr.fill()
    cr.set_source_rgb(*_hex_rgb(fg))
    cr.move_to(x + (bw - tw) / 2, y + (bh - th) / 2)
    PangoCairo.show_layout(cr, layout)


def render_icon(spec, color, badge=""):
    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, ICON_SIZE, ICON_SIZE)
    cr = cairo.Context(surface)
    cr.set_source_rgba(0, 0, 0, 0)
    cr.paint()

    if spec["kind"] == "theme":
        path = _theme_icon_path(spec["names"], spec.get("hint", ICON_SIZE))
        if path:
            _paint_file(cr, path)
    elif spec["kind"] == "file":
        if os.path.isfile(spec["path"]):
            _paint_file(cr, spec["path"])
    else:
        _paint_glyph(cr, spec["text"], color)

    if not spec.get("raw"):
        # 染色: 保留 alpha, 把 RGB 整体换成状态色 (主题图标不保证 currentColor)
        cr.save()
        cr.set_operator(cairo.OPERATOR_IN)
        cr.set_source_rgb(*_hex_rgb(color))
        cr.paint()
        cr.restore()

    if badge and not spec.get("raw"):
        _paint_badge(cr, badge, BADGE_BG, BADGE_FG)
    surface.flush()
    return Gdk.pixbuf_get_from_surface(surface, 0, 0, ICON_SIZE, ICON_SIZE)


BADGE_BG = "#f7768e"
BADGE_FG = "#ffffff"
NODE_INFO = Gio.DBusNodeInfo.new_for_xml(SNI_XML).interfaces[0]


class TrayItem:
    """一个指示器: 一条独立 D-Bus 连接 + 一个 SNI item。"""

    def __init__(self, key):
        self.key = key
        self.id = "dwm-tray-" + key
        self.conn = None
        self.icon = GLib.Variant("a(iiay)", [])
        self.tooltip = ""
        self.menu_key = key
        self.want_visible = False
        self.last = None
        self.popup_src = 0

    # -- SNI 接口 --
    def _props(self):
        return {
            "Category": GLib.Variant("s", "ApplicationStatus"),
            "Id": GLib.Variant("s", self.id),
            "Title": GLib.Variant("s", self.id),
            "Status": GLib.Variant("s", "Active" if self.want_visible else "Passive"),
            "IconName": GLib.Variant("s", ""),
            "IconThemePath": GLib.Variant("s", ""),
            "IconPixmap": self.icon,
            "ToolTip": GLib.Variant("(sa(iiay)ss)", ("", [], self.tooltip, "")),
        }

    def _act(self, action):
        subprocess.Popen([STATUSCMD, str(ST[self.key]), str(ACT[action])],
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL, start_new_session=True)

    def _popup(self, x, y):
        menu = Gtk.Menu()
        for label, action in MENUS[self.menu_key]:
            item = Gtk.MenuItem(label=label)
            item.connect("activate", lambda _w, a=action: self._act(a))
            menu.append(item)
        menu.show_all()
        menu.popup(None, None, lambda _m, _x, _y, _d: (x, y, True), None, 0, 0)

    def _popup_later(self, x, y):
        """等右键松开再弹 (见 POPUP_POLL_MS 注释)。重复调用只保留最后一次。"""
        if self.popup_src:
            GLib.source_remove(self.popup_src)
        deadline = GLib.get_monotonic_time() + POPUP_GIVEUP_MS * 1000
        self.popup_src = GLib.timeout_add(POPUP_POLL_MS, self._popup_when_released,
                                          x, y, deadline)

    def _popup_when_released(self, x, y, deadline):
        if _button_held() and GLib.get_monotonic_time() < deadline:
            return GLib.SOURCE_CONTINUE
        self.popup_src = 0
        self._popup(x, y)
        return GLib.SOURCE_REMOVE

    def _on_call(self, conn, sender, path, iface, method, params, inv):
        if method == "Get":
            # Properties.Get 的参数是 (interface, property): 属性名在末尾。
            # 取 [0] 会拿到接口名 → 永远回退空串, snixembed 的 NewIcon 更新失效。
            name = params.unpack()[-1]
            inv.return_value(GLib.Variant("(v)", (self._props().get(name, GLib.Variant("s", "")),)))
        elif method == "GetAll":
            inv.return_value(GLib.Variant("(a{sv})", (self._props(),)))
        elif method == "Activate":
            self._act("left")
            inv.return_value(None)
        elif method == "SecondaryActivate":
            self._act("middle")
            inv.return_value(None)
        elif method == "ContextMenu":
            x, y = params.unpack()
            self._popup_later(x, y)
            inv.return_value(None)
        elif method == "Scroll":
            delta, _orient = params.unpack()
            self._act("scroll-up" if delta > 0 else "scroll-down")
            inv.return_value(None)
        else:
            inv.return_value(None)

    # -- 连接生命周期 --
    def _register_with_watcher(self):
        try:
            self.conn.call_sync(WATCHER_NAME, WATCHER_PATH, WATCHER_NAME,
                                "RegisterStatusNotifierItem",
                                GLib.Variant("(s)", (self.conn.get_unique_name(),)),
                                None, Gio.DBusCallFlags.NONE, -1, None)
            return True
        except GLib.Error:
            return False  # watcher 未起; 名字出现时会统一重注册

    def show(self):
        flags = (Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT |
                 Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION)
        self.conn = Gio.DBusConnection.new_for_address_sync(
            GLib.getenv("DBUS_SESSION_BUS_ADDRESS"), flags, None, None)
        self.conn.register_object(PATH, NODE_INFO, self._on_call, None, None)
        self._register_with_watcher()

    def hide(self):
        if not self.conn:
            return
        try:
            self.conn.close_sync(None)
        except GLib.Error:
            pass
        self.conn = None

    def apply(self, payload):
        self.want_visible = payload["visible"]
        self.tooltip = payload["tooltip"]
        self.menu_key = payload["menu"]
        if not payload["visible"]:
            self.hide()
            return
        pb = render_icon(payload["icon"], payload["color"], payload["badge"])
        self.icon = pixmap_variant(pb)
        if self.conn:
            self.conn.emit_signal(None, PATH, IFACE, "NewIcon", None)
            self.conn.emit_signal(None, PATH, IFACE, "NewToolTip", None)
        else:
            # 首次显示: 属性就绪后再注册, snixembed 建 item 时会立刻读
            self.show()


def watcher_watch(items):
    """snixembed 重启 (切主题) 后 watcher 是新的空列表, 必须重新注册。"""
    def appeared(_conn, _name, _owner):
        for item in items:
            if item.conn:
                item._register_with_watcher()
        return

    Gio.bus_watch_name(Gio.BusType.SESSION, WATCHER_NAME,
                       Gio.BusNameWatcherFlags.NONE, appeared, None)


def main():
    os.makedirs(os.path.dirname(LOCK_PATH), exist_ok=True)
    lock = open(LOCK_PATH, "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        return 0  # 已有实例

    Gtk.init([])
    colors = load_colors()
    global BADGE_BG
    BADGE_BG = colors["red"]

    items = {key: TrayItem(key) for key in ST}
    watcher_watch(list(items.values()))

    blink_on = True

    def tick():
        nonlocal blink_on
        for key, item in items.items():
            payload = blink_payload(compute(key, colors), blink_on, colors["black"])
            if payload == item.last:
                continue
            try:
                item.apply(payload)
            except Exception:  # 单个图标渲染/注册失败不能拖死整个 daemon
                continue
            item.last = payload
        blink_on = not blink_on
        return True

    tick()
    GLib.timeout_add(500, tick)

    loop = GLib.MainLoop()
    GLibUnix.signal_add(GLib.PRIORITY_HIGH, signal.SIGTERM, lambda: (loop.quit(), False)[1])
    GLibUnix.signal_add(GLib.PRIORITY_HIGH, signal.SIGINT, lambda: (loop.quit(), False)[1])
    loop.run()
    for item in items.values():
        item.hide()
    return 0


if __name__ == "__main__":
    sys.exit(main())
