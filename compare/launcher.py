#!/usr/bin/env python3
"""Compares Swen and its launcher with rofi, off screen on one X server.

    compare/launcher.py [--names=3000] [--rounds=5] [--shots=DIR]

Both offer the same made-up programs in PATH, in a window as wide, with as many
rows and the same font. A step is a key, and lasts until its picture is on the
screen. CPU time counts everyone who works for it: the X server, and for Swen
both Swen and the launcher. Build swen and the launcher first.
"""
import ctypes, os, signal, statistics, subprocess, sys, tempfile, time
from PIL import ImageGrab

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
W, H = 1280, 720
CONTROL, ALT, ESCAPE, BACKSPACE, DOWN = 0xffe3, 0xffe9, 0xff1b, 0xff08, 0xff54
WORDS = "net file image system user audio video text font disk print scan key light power sound mail note clock map".split()
THEME = """* { font: "Liberation Sans 11"; } window { width: 640px; } listview { lines: 15; }
element-icon { enabled: false; }"""


def option(name, default):
    for a in sys.argv[1:]:
        if a.startswith(f"--{name}="):
            return a.split("=", 1)[1]
    return default


class Image(ctypes.Structure):
    _fields_ = [("width", ctypes.c_int), ("height", ctypes.c_int), ("xoffset", ctypes.c_int), ("format", ctypes.c_int),
                ("data", ctypes.POINTER(ctypes.c_char)), ("byte_order", ctypes.c_int), ("unit", ctypes.c_int),
                ("bit_order", ctypes.c_int), ("pad", ctypes.c_int), ("depth", ctypes.c_int), ("line", ctypes.c_int)]


class Screen:
    def __init__(self, display):
        self.x, self.t = ctypes.CDLL("libX11.so.6"), ctypes.CDLL("libXtst.so.6")
        self.x.XOpenDisplay.restype = ctypes.c_void_p
        self.x.XDefaultRootWindow.restype = ctypes.c_ulong
        self.x.XGetImage.restype = ctypes.POINTER(Image)
        self.x.XGetImage.argtypes = [ctypes.c_void_p, ctypes.c_ulong] + [ctypes.c_int] * 4 + [ctypes.c_ulong, ctypes.c_int]
        self.x.XDestroyImage.argtypes = [ctypes.c_void_p]
        self.x.XKeysymToKeycode.argtypes = [ctypes.c_void_p, ctypes.c_ulong]
        self.d = ctypes.c_void_p(self.x.XOpenDisplay(display.encode()))
        self.root = self.x.XDefaultRootWindow(self.d)

    def focus(self):
        """Gives the keyboard to the only window there is, as a window manager would."""
        r, p, n, kids = ctypes.c_ulong(), ctypes.c_ulong(), ctypes.c_uint(), ctypes.POINTER(ctypes.c_ulong)()
        self.x.XQueryTree(self.d, ctypes.c_ulong(self.root), ctypes.byref(r), ctypes.byref(p), ctypes.byref(kids), ctypes.byref(n))
        self.x.XGetWindowAttributes.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.c_void_p]
        for i in range(n.value):
            size = (ctypes.c_int * 40)()
            self.x.XGetWindowAttributes(self.d, kids[i], size)
            if size[2] == W:
                self.x.XSetInputFocus(self.d, ctypes.c_ulong(kids[i]), 1, 0)

    def look(self, box):
        x, y, w, h = box
        i = self.x.XGetImage(self.d, self.root, x, y, w, h, 0xffffffff, 2)
        data = ctypes.string_at(i.contents.data, i.contents.line * h)
        self.x.XDestroyImage(i)
        return data

    def key(self, sym, *states):
        code = self.x.XKeysymToKeycode(self.d, sym if isinstance(sym, int) else ord(sym))
        for s in states or (1, 0):
            self.t.XTestFakeKeyEvent(self.d, code, s, 0)
        self.x.XFlush(self.d)

    def shortcut(self):
        for k in (CONTROL, ALT):
            self.key(k, 1)
        self.key(" ")
        for k in (ALT, CONTROL):
            self.key(k, 0)

    def until(self, done, box, limit=5):
        """Seconds until the picture in the box is as `done` wants it, or None."""
        began = time.monotonic()
        while not done(self.look(box)):
            if time.monotonic() - began > limit:
                return None
            time.sleep(0.0003)
        return time.monotonic() - began


def cpu(pids):
    return sum(time.clock_gettime((~p << 3) | 2) for p in pids)


def memory(pids):
    """MB that only these programs use."""
    own = 0
    for p in pids:
        for line in open(f"/proc/{p}/smaps_rollup"):
            if line.startswith(("Private_Clean", "Private_Dirty")):
                own += int(line.split()[1])
    return own / 1024


def named(name):
    out = []
    for p in os.listdir("/proc"):
        try:
            if p.isdigit() and os.readlink(f"/proc/{p}/exe") == name:
                out.append(int(p))
        except OSError:
            pass
    return out


def main():
    names, rounds, shots = int(option("names", 3000)), int(option("rounds", 5)), option("shots", "")
    tmp = tempfile.TemporaryDirectory(prefix="swen-rofi-")
    os.mkdir(tmp.name + "/bin")
    for i in range(names):
        name = f"{WORDS[i % 20]}-{WORDS[i // 20 % 20]}-{i}"
        with open(f"{tmp.name}/bin/{name}", "w") as f:
            f.write("#!/bin/sh\n")
        os.chmod(f.name, 0o755)
    with open(tmp.name + "/desk.swen", "w") as f:
        f.write("root { system { } desktop { size ($screen_width, $screen_height) background (0, 0, 0, 255) } }")
    r, w = os.pipe()
    server = subprocess.Popen(["Xvfb", f":{100 + os.getpid() % 20000}", "-displayfd", str(w), "-screen", "0", f"{W}x{H}x24", "-nolisten", "tcp", "-noreset"],
                              pass_fds=[w], stderr=subprocess.DEVNULL)
    os.close(w)
    display = ":" + os.read(r, 16).decode().strip()
    env = dict(os.environ, DISPLAY=display, XDG_RUNTIME_DIR=tmp.name, XDG_CACHE_HOME=tmp.name, XDG_CONFIG_HOME=tmp.name,
               SDL_VIDEODRIVER="x11", SDL_FRAMEBUFFER_ACCELERATION="0", PATH=tmp.name + "/bin")
    for k in ("WAYLAND_DISPLAY", "SWEN_SOCKET"):
        env.pop(k, None)
    screen = Screen(display)
    results = {}
    try:
        for name in ("Swen", "rofi"):
            rows = {k: [] for k in ("start", "start cpu", "type", "type cpu", "down", "down cpu", "app", "all", "idle cpu")}
            swen = None
            if name == "Swen":
                swen = subprocess.Popen([ROOT + "/bin/swen", "run", tmp.name + "/desk.swen", "--size", f"{W}x{H}",
                                         "--launcher", ROOT + "/bin/swen-launcher"], env=env, stderr=subprocess.DEVNULL)
                time.sleep(1.2)
                screen.focus()
                screen.x.XWarpPointer(screen.d, 0, ctypes.c_ulong(screen.root), 0, 0, 0, 0, 5, 5)
                screen.x.XFlush(screen.d)
                time.sleep(0.2)
            base = [server.pid] + ([swen.pid] if swen else [])

            def launch():
                if swen:
                    return screen.shortcut()
                return subprocess.Popen(["/usr/bin/rofi", "-x11", "-no-config", "-show", "run", "-theme-str", THEME],
                                        env=env, stderr=subprocess.DEVNULL)

            def apps(app):
                pids = [app.pid] if app else named(ROOT + "/bin/swen-launcher")
                assert len(pids) == 1, (name, pids)
                return pids

            def leave(app):
                screen.key(ESCAPE)
                if app:
                    app.wait(5)
                time.sleep(0.25)
            # Where its window is, and strips of it that show the query and the rows.
            app = launch()
            time.sleep(1)
            x0, y0, x1, y1 = (picture := ImageGrab.grab(xdisplay=display).convert("RGB")).getbbox()
            height = y1 - y0
            if shots:
                picture.save(f"{shots}/{name}.png")
            leave(app)
            for turn in range(rounds):
                if swen:  # each app opens a step further, and frame and all it is 2 larger
                    step = (2 * turn + 1) % 8 * 32
                    x0, y0 = 38 + step, min(40 + step, H - (height - 4)) - 2
                    y1 = y0 + height
                query, names_ = (x0 + 14, y0 + 8, 80, 30), (x0 + 12, y0 + 8, 160, y1 - y0 - 12)
                steps = (("type", list("net-fi") + [BACKSPACE] * 6, query), ("down", [DOWN] * 30, names_))
                # Time: looks at the screen all the while, which costs the X server.
                empty, began = screen.look(names_), time.monotonic()
                app, last = launch(), empty
                while time.monotonic() - began < 5:
                    now = screen.look(names_)
                    if now != last:
                        last, ready = now, time.monotonic()
                    elif last != empty and time.monotonic() - ready > 0.25:
                        break
                    time.sleep(0.0003)
                rows["start"].append((ready - began) * 1e3)
                for row, keys, box in steps:
                    took = []
                    for k in keys:
                        seen, t = screen.look(box), time.monotonic()
                        screen.key(k)
                        if screen.until(lambda now: now != seen, box) is None:
                            ImageGrab.grab(xdisplay=display).save((shots or tmp.name) + "/stuck.png")
                            raise SystemExit(f"{name}: key {len(took) + 1} of '{row}' changed nothing")
                        took.append(time.monotonic() - t)
                        time.sleep(0.05)
                    rows[row].append(statistics.median(took) * 1e3)
                leave(app)
                # CPU: nobody looks.
                before = cpu(base)
                app = launch()
                time.sleep(0.7)
                pids = base + apps(app)
                rows["start cpu"].append((cpu(pids) - before) * 1e3)
                for row, keys, box in steps:
                    before = cpu(pids)
                    for k in keys:
                        screen.key(k)
                        time.sleep(0.05)
                    rows[row + " cpu"].append((cpu(pids) - before) / len(keys) * 1e3)
                before = cpu(pids)
                time.sleep(0.5)
                rows["idle cpu"].append((cpu(pids) - before) * 2e3)
                rows["app"].append(memory(apps(app)))
                rows["all"].append(memory(pids[1:]))
                leave(app)
            if swen:
                swen.send_signal(signal.SIGTERM)
                swen.wait(5)
            results[name] = rows
    finally:
        for p in named(ROOT + "/bin/swen-launcher"):
            if open(f"/proc/{p}/environ").read().find(tmp.name) >= 0:
                os.kill(p, 15)
        server.terminate()
        tmp.cleanup()
    print(f"{names} names, medians of {rounds} runs (lowest-highest)")
    print(f"{'':34}{'Swen':>24}{'rofi':>24}")
    for key, title in (("start", "from the shortcut to the list, ms"), ("start cpu", "  CPU ms"),
                       ("type", "a typed letter, ms"), ("type cpu", "  CPU ms"),
                       ("down", "one row down, ms"), ("down cpu", "  CPU ms"),
                       ("idle cpu", "CPU ms in an idle second"), ("app", "memory of the launcher, MB"), ("all", "  and of Swen, MB")):
        cells = [f"{statistics.median(v):.2f} ({min(v):.2f}-{max(v):.2f})" for v in (results[n][key] for n in ("Swen", "rofi"))]
        print(f"{title:34}{cells[0]:>24}{cells[1]:>24}")


if __name__ == "__main__":
    main()
