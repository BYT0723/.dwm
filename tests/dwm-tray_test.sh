#!/usr/bin/env bash
# 状态托盘 (dwm-tray.py, StatusNotifierItem) 回归测试:
#   A. 与 status-ids.sh / dwm-statuscmd.sh 的 id 与菜单约定一致
#   B. 未读数 → 显隐 + 角标 (0 隐藏, 1..99 原数, >99 → 99+)
#   C. proxy 缓存解析 (dae/sing-box, 空缓存 = 确实都没跑)
#   D. mpd / docker / screencast 状态与配色
#   E. IconPixmap 序列化 (ARGB32 网络字节序)
#   F. 静态守卫: 不再依赖 yad / hicolor / magick; 启动入口已切到 .py
#
# 运行: bash tests/dwm-tray_test.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

python3 - "$REPO" <<'PY'
import importlib.util
import os
import sys
import tempfile
import time

sys.dont_write_bytecode = True

repo = sys.argv[1]
spec = importlib.util.spec_from_file_location("dwm_tray", os.path.join(repo, "dwm-tray.py"))
dt = importlib.util.module_from_spec(spec)
spec.loader.exec_module(dt)

from gi.repository import GdkPixbuf

fail = 0
passed = 0


def ok(name):
    global passed
    passed += 1
    print(f"  ok   {name}")


def no(name, extra=""):
    global fail
    fail += 1
    print(f"  FAIL {name}{(' (' + extra + ')') if extra else ''}")


def check(name, cond, extra=""):
    ok(name) if cond else no(name, extra)


def eq(name, got, want):
    check(name, got == want, f"got={got!r} want={want!r}")


tmp = tempfile.mkdtemp()
dt.CACHE_DIR = tmp
dt.SCREENCAST_PID_PATH = os.path.join(tmp, "screencast_pid")
COLORS = dict(dt.DEFAULT_COLORS)

# ---------- A. 约定 ----------
print("A. contract")
st = {}
with open(os.path.join(repo, "status-ids.sh"), encoding="utf-8") as f:
    for line in f:
        key, sep, val = line.partition("=")
        if sep and key.startswith("ST_") and not key.endswith("_BYTE") and val.strip().isdigit():
            st[key[len("ST_"):].lower()] = int(val)
for key, sid in dt.ST.items():
    eq(f"A1 ST {key} 与 status-ids.sh 一致", sid, st.get(key))
eq("A2 动作码 1..5", list(dt.ACT.values()), [1, 2, 3, 4, 5])
check("A3 每个指示器都有右键菜单", all(k in dt.MENUS for k in dt.ST))
check("A4 菜单动作全部已定义",
      all(a in dt.ACT for items in dt.MENUS.values() for _l, a in items))
eq("A5 mpd 菜单顺序", [l for l, _a in dt.MENUS["mpd"]],
   ["Open MPD", "Volume +", "Volume -", "Stop MPD", "rmpc"])
eq("A6 图标源 7 + proxy 2 变体", sorted(dt.ICON_SPECS),
   sorted(["mail", "rss", "notify", "screencast", "mpd", "docker",
           "proxy:dae", "proxy:sing-box"]))

# ---------- B. 未读数 ----------
print("B. unread / badge")
eq("B1 缺缓存 → None", dt.read_unread(os.path.join(tmp, "nope")), None)
p = os.path.join(tmp, "mail-unread")
open(p, "w").write("abc\n")
eq("B2 脏值 → None", dt.read_unread(p), None)
open(p, "w").write("3\n")
eq("B3 正常值", dt.read_unread(p), 3)
eq("B4a badge 0 → 空", dt.badge_text(0), "")
eq("B4b badge 1", dt.badge_text(1), "1")
eq("B4c badge 99", dt.badge_text(99), "99")
eq("B4d badge 100 → 99+", dt.badge_text(100), "99+")
eq("B4e badge None → 空", dt.badge_text(None), "")

mail = dt.compute("mail", COLORS)
eq("B5 unread=3 → 可见", mail["visible"], True)
eq("B6 badge=3", mail["badge"], "3")
eq("B7 tooltip", mail["tooltip"], "Mail: 3 unread")
open(p, "w").write("0\n")
mail = dt.compute("mail", COLORS)
eq("B8 unread=0 → 隐藏", mail["visible"], False)
eq("B9 隐藏时无角标", mail["badge"], "")
open(os.path.join(tmp, "rss-unread"), "w").write("120\n")
rss = dt.compute("rss", COLORS)
eq("B10 rss 120 → 99+", rss["badge"], "99+")
eq("B11 rss tooltip 保留真实数", rss["tooltip"], "RSS: 120 unread")

# ---------- C. proxy ----------
print("C. proxy")
pp = os.path.join(tmp, "proxy-state")
open(pp, "w").write("dae=running\n")
pr = dt.compute("proxy", COLORS)
eq("C1 dae running → 可见", pr["visible"], True)
eq("C2 dae running → dae 图标", pr["icon"]["path"].endswith("dae.svg"), True)
eq("C3 dae running → 默认菜单", pr["menu"], "proxy")
eq("C4 dae running → 白色", pr["color"], COLORS["white"])
open(pp, "w").write("dae=suspended\n")
eq("C5 suspended → 黄色", dt.compute("proxy", COLORS)["color"], COLORS["yellow"])
open(pp, "w").write("sing-box=running\n")
pr = dt.compute("proxy", COLORS)
eq("C6 sing-box → sing-box 图标", pr["icon"]["path"].endswith("sing-box.svg"), True)
eq("C7 sing-box → 变体菜单", pr["menu"], "proxy:sing-box")
open(pp, "w").write("")
eq("C8 空缓存 (都没跑) → 隐藏", dt.compute("proxy", COLORS)["visible"], False)

# ---------- D. mpd / docker / screencast ----------
print("D. mpd/docker/screencast")
mp = os.path.join(tmp, "mpd-status")
open(mp, "w").write("Song - Artist|playing\n")
m = dt.compute("mpd", COLORS)
eq("D1 playing → 可见/蓝", (m["visible"], m["color"]), (True, COLORS["blue"]))
eq("D2 playing tooltip", m["tooltip"], "Playing: Song - Artist")
open(mp, "w").write("Song & Co|pause\n")
m = dt.compute("mpd", COLORS)
eq("D3 pause → 白", m["color"], COLORS["white"])
eq("D4 tooltip 转义 markup", m["tooltip"], "MPD: pause: Song &amp; Co")
dp = os.path.join(tmp, "docker-count")
open(dp, "w").write("3 5 0 0\n")
d = dt.compute("docker", COLORS)
eq("D5 docker 运行 → 蓝", d["color"], COLORS["blue"])
eq("D6 docker tooltip", d["tooltip"], "Docker: 3/5 running")
open(dp, "w").write("3 5 1 0\n")
eq("D7 unhealthy → 红", dt.compute("docker", COLORS)["color"], COLORS["red"])
open(dt.SCREENCAST_PID_PATH, "w").write(f"{os.getpid()}\n")
eq("D8 pid 存活 → 可见", dt.compute("screencast", COLORS)["visible"], True)
open(dt.SCREENCAST_PID_PATH, "w").write("999999\n")
eq("D9 pid 消失 → 隐藏", dt.compute("screencast", COLORS)["visible"], False)

# ---------- E. IconPixmap ----------
print("E. IconPixmap")
from gi.repository import GLib
# 半透明红 + 不透明绿 (RGBA 内存序)
raw = GLib.Bytes.new(bytes([255, 0, 0, 128, 0, 255, 0, 255]))
pb = GdkPixbuf.Pixbuf.new_from_bytes(raw, GdkPixbuf.Colorspace.RGB, True, 8, 2, 1, 8)
w, h, data = dt.pixmap_variant(pb).unpack()[0]
eq("E1 尺寸", (w, h), (2, 1))
eq("E2 ARGB 网络字节序 (A,R,G,B)", bytes(data), bytes([128, 255, 0, 0, 255, 0, 255, 0]))
check("E3 每像素 4 字节", len(data) == 2 * 1 * 4)

# ---------- F. 静态守卫 ----------
print("F. static")
src = open(os.path.join(repo, "dwm-tray.py"), encoding="utf-8").read()
check("F1 不再用 yad 渲染图标", "yad --notification" not in src and "tray-icon.sh" not in src)
check("F2 不写图标主题目录", "icons/hicolor" not in src and "gtk-update-icon-cache" not in src)
check("F3 不依赖 magick", "magick" not in src)
auto = open(os.path.join(repo, "autostart.sh"), encoding="utf-8").read()
check("F4 autostart 启动 dwm-tray.py", "dwm-tray.py" in auto)
theme = open(os.path.join(repo, "tools/theme.sh"), encoding="utf-8").read()
check("F5 切主题重启 dwm-tray.py", "dwm-tray.py" in theme)
check("F6 旧 bash 实现已删除",
      not os.path.exists(os.path.join(repo, "dwm-tray.sh"))
      and not os.path.exists(os.path.join(repo, "tools/tray-icon.sh")))

# ---------- G. dunstctl 行为 ----------
print("G. notify (dunstctl)")
bin = os.path.join(tmp, "bin")
os.makedirs(bin, exist_ok=True)
with open(os.path.join(bin, "dunstctl"), "w") as f:
    f.write("""#!/bin/sh
case "${MOCK_DUNST:-0}" in
hang) exec sleep 5 ;;
fail) exit 1 ;;
dirty) echo abc; exit 0 ;;
*) echo "${MOCK_DUNST:-0}" ;;
esac
""")
with open(os.path.join(bin, "pgrep"), "w") as f:
    f.write("""#!/bin/sh
[ "$2" = "${MOCK_PGREP:-none}" ]
""")
for name in ("dunstctl", "pgrep"):
    os.chmod(os.path.join(bin, name), 0o755)
os.environ["PATH"] = bin + ":" + os.environ["PATH"]

os.environ["MOCK_DUNST"] = "4"
n = dt.compute("notify", COLORS)
eq("G1 未读 4 → 可见/角标 4", (n["visible"], n["badge"]), (True, "4"))
eq("G2 tooltip 带计数", n["tooltip"], "Notifications: 4")
os.environ["MOCK_DUNST"] = "0"
eq("G3 0 → 隐藏", dt.compute("notify", COLORS)["visible"], False)
os.environ["MOCK_DUNST"] = "dirty"
eq("G4 脏输出 → 隐藏", dt.compute("notify", COLORS)["visible"], False)
os.environ["MOCK_DUNST"] = "fail"
eq("G5 dunstctl 失败 → 静默隐藏", dt.compute("notify", COLORS)["visible"], False)
os.environ["MOCK_DUNST"] = "hang"
t0 = time.monotonic()
dt.compute("notify", COLORS)
elapsed = time.monotonic() - t0
check(f"G6 dunstctl 卡死时限时返回 ({elapsed:.2f}s)", elapsed < 2.5)

# G7: Properties.Get 的参数是 (interface, property), 必须取 property 名。
# snixembed 的 NewIcon 更新走单属性 Get, 取错参数会让图标永远停在首帧 (角标不更新)。
class _Inv:
    def __init__(self):
        self.value = None

    def return_value(self, v):
        self.value = v

inv = _Inv()
dt.TrayItem("notify")._on_call(
    None, None, "/StatusNotifierItem", "org.freedesktop.DBus.Properties",
    "Get", dt.GLib.Variant("(ss)", ("org.kde.StatusNotifierItem", "Id")), inv)
eq("G7 Get(interface, property) 返回 Id", inv.value.unpack(), ("dwm-tray-notify",))

# G8-G11: 右键弹菜单必须等按键松开。右键按下时 snixembed 持有指针的隐式 grab,
# 跨进程的 GtkMenu 抢不到 grab 会立刻被 GTK 收掉 —— 真人右键(按住 >50ms)表现为
# 没反应, 只有瞬时 press+release (xdotool click) 才碰巧能弹。
print("G8-G11 context menu popup (implicit grab)")
item = dt.TrayItem("mpd")
pops = []
item._popup = lambda x, y: pops.append((x, y))
dt._button_held = lambda: True
soon = dt.GLib.get_monotonic_time() + 10 ** 6
eq("G8 按住时暂不弹", item._popup_when_released(10, 20, soon), dt.GLib.SOURCE_CONTINUE)
check("G9 按住时未调用 _popup", pops == [])
dt._button_held = lambda: False
eq("G10 松开后弹出", item._popup_when_released(10, 20, soon), dt.GLib.SOURCE_REMOVE)
eq("G10b 坐标透传", pops, [(10, 20)])
dt._button_held = lambda: True
pops.clear()
eq("G11 超过上限兜底仍弹一次",
   item._popup_when_released(11, 21, dt.GLib.get_monotonic_time() - 1),
   dt.GLib.SOURCE_REMOVE)
eq("G11b 兜底坐标透传", pops, [(11, 21)])
calls = []
orig_timeout_add, orig_source_remove = dt.GLib.timeout_add, dt.GLib.source_remove
dt.GLib.timeout_add = lambda ms, fn, *a: (calls.append("add"), 100 + len(calls))[1]
dt.GLib.source_remove = lambda sid: calls.append(("rm", sid))
item.popup_src = 0
item._popup_later(1, 2)
first = item.popup_src
item._popup_later(3, 4)
dt.GLib.timeout_add, dt.GLib.source_remove = orig_timeout_add, orig_source_remove
eq("G12 连续右键取消上一次轮询", calls, ["add", ("rm", first), "add"])
check("G13 ContextMenu 不再同步弹菜单",
      "GLib.idle_add(self._popup" not in src and "self._popup_later(x, y)" in src)

# ---------- H. proxy pgrep 回退 ----------
print("H. proxy fallback")
try:
    os.unlink(os.path.join(tmp, "proxy-state"))
except OSError:
    pass
os.environ["MOCK_PGREP"] = "dae"
pr = dt.compute("proxy", COLORS)
eq("H1 无缓存 + dae 在跑 → 可见/dae 图标",
   (pr["visible"], pr["icon"]["path"].endswith("dae.svg")), (True, True))
os.environ["MOCK_PGREP"] = "sing-box"
pr = dt.compute("proxy", COLORS)
eq("H2 仅 sing-box → sing-box 图标/变体菜单",
   (pr["icon"]["path"].endswith("sing-box.svg"), pr["menu"]), (True, "proxy:sing-box"))
os.environ["MOCK_PGREP"] = "none"
eq("H3 都没有 → 隐藏", dt.compute("proxy", COLORS)["visible"], False)

# ---------- I. load_colors: color0..7 → ANSI 名称 ----------
print("I. load_colors")
names = ["black", "red", "green", "yellow", "blue", "magenta", "cyan", "white"]
q = "\n".join(f"palette.color{i}: #{i:06x}" for i in range(8))
q += "\npalette.color8: #888888\npalette.background: #e1e2e7\npalette.foreground: #3760bf\n"
lc = dt.load_colors(q)
for i, name in enumerate(names):
    eq(f"I1 color{i} → {name}", lc[name], f"#{i:06x}")
legacy = dt.load_colors("dwm.col_color0: #999999\n")
eq("I2 旧 dwm.col_* 键不再生效", legacy["black"], dt.DEFAULT_COLORS["black"])

# ---------- J. 闪烁 (mail/rss/notify 未读 > 0 时整图标 yellow <-> bg) ----------
print("J. blink")
open(p, "w").write("2\n")
eq("J1 mail 未读 > 0 → blink", dt.compute("mail", COLORS).get("blink"), True)
open(os.path.join(tmp, "rss-unread"), "w").write("5\n")
eq("J2 rss 未读 > 0 → blink", dt.compute("rss", COLORS).get("blink"), True)
os.environ["MOCK_DUNST"] = "4"
eq("J3 notify 未读 > 0 → blink", dt.compute("notify", COLORS).get("blink"), True)
open(p, "w").write("0\n")
eq("J4 mail 无未读 → 不 blink", dt.compute("mail", COLORS).get("blink"), False)
os.environ["MOCK_DUNST"] = "0"
eq("J5 notify 无未读 → 不 blink", dt.compute("notify", COLORS).get("blink"), False)
eq("J6 闪烁开关默认关闭", dt.BLINK_ENABLED, False)
dt.BLINK_ENABLED = True
bp = dict(visible=True, color=COLORS["yellow"], badge="2", blink=True, tooltip="x")
eq("J7 on 相位原样", dt.blink_payload(bp, True, COLORS["black"]), bp)
off = dt.blink_payload(bp, False, COLORS["black"])
eq("J8 off 相位 → 背景色/无角标", (off["color"], off["badge"]), (COLORS["black"], ""))
other = dict(visible=True, color=COLORS["blue"], badge="", blink=False, tooltip="y")
eq("J9 非 blink 指示器 off 相位不受影响", dt.blink_payload(other, False, COLORS["black"]), other)
check("J10 tick 用 500ms",
      "blink_payload(" in src and "GLib.timeout_add(500, tick)" in src)
dt.BLINK_ENABLED = False
eq("J11 开关关闭时 off 相位原样", dt.blink_payload(bp, False, COLORS["black"]), bp)

print()
print(f"{passed} passed, {fail} failed")
sys.exit(0 if fail == 0 else 1)
PY
