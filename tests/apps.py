#!/usr/bin/env python3
"""Tests apps against a running Swen, off screen: doxa run build.doxa -- apps

It speaks the protocol by itself, so that a mistake shared by both ends of
src/protocol.doxa shows, and it can break the rules.
"""
import ctypes, os, random, signal, socket, struct, subprocess, sys, tempfile, time
from PIL import Image, ImageChops, ImageGrab

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SWEN, DEMO = ROOT + "/bin/swen", ROOT + "/bin/swen-demo"
HELLO, OPEN, BATCH, CLOSE = 1, 2, 3, 4
WELCOME, REJECTED, SHOWN = 101, 102, 103
VERSION = 2
NODES, TEXT = 20000, 4 * 1024 * 1024
DESK = "root { system { %s } desktop { size ($screen_width, $screen_height) background (44, 58, 72, 255) } }"
LOOK = 'id a size (200, 100) %s background (%d, 90, 60, 255) nodes [ text { id t position (10, 10) body "%s" } rect { id r position (150, 50) size (100, 100) } ]'


def text(s):
    b = s if isinstance(s, bytes) else s.encode()
    return struct.pack("<I", len(b)) + b


class App:
    def __init__(self, hello=True):
        self.s = socket.socket(socket.AF_UNIX)
        self.s.connect(PATH)
        self.s.settimeout(5)
        if hello:
            self.send(HELLO, struct.pack("<i", VERSION) + text("test"))
            assert self.read() == (WELCOME, struct.pack("<iiiii", VERSION, 800, 600, NODES, TEXT))

    def send(self, kind, body=b""):
        self.s.sendall(struct.pack("<II", len(body), kind) + body)

    def read(self):
        """The next message, or None when the connection is over."""
        def exactly(n):
            b = b""
            while len(b) < n:
                try:
                    more = self.s.recv(n - len(b))
                except ConnectionResetError:
                    return None
                if not more:
                    return None
                b += more
            return b
        head = exactly(8)
        if head is None:
            return None
        size, kind = struct.unpack("<II", head)
        return kind, exactly(size)

    def open(self, color=200, body="hello"):
        self.send(OPEN, text("app { " + LOOK % ("", color, body) + " }"))
        return self

    def batch(self, number, *ops):
        self.send(BATCH, struct.pack("<i", number) + b"".join(ops))

    def result(self, number):
        """The complaints about a batch, once it is on the screen."""
        why = []
        while True:
            m = self.read()
            assert m, "cut off"
            kind, body = m
            if kind == REJECTED:
                why.append(body[8:].decode(errors="replace"))
            elif kind == SHOWN and struct.unpack("<i", body)[0] >= number:
                return why

    def cut_off(self):
        while True:
            m = self.read()
            if m is None:
                return True


def op(code, node, tail=b""):
    """An op on a node named by a text, or by a number."""
    name = struct.pack("<i", node) if isinstance(node, int) else struct.pack("<i", -1) + text(node)
    return struct.pack("<i", code) + name + tail


def set_text(node, s): return op(1, node, text(s))
def set_position(node, x, y): return op(4, node, struct.pack("<dd", x, y))
def set_property(node, key, value): return op(8, node, text(key) + text(value))
def insert(node, i, markup): return op(9, node, text(markup) + struct.pack("<i", i))


def grab(w=800, h=600):
    return ImageGrab.grab(xdisplay=DISPLAY).crop((0, 0, w, h)).convert("RGB")


def expect(what, apps, w=800, h=600):
    """The window shows just what a file with these apps would."""
    with open(TMP + "/want.swen", "w") as f:
        f.write(DESK % " ".join("app { " + a + " }" for a in apps))
    subprocess.run([SWEN, "shot", f.name, TMP + "/want.png", "--size", f"{w}x{h}"], check=True)
    want = Image.open(TMP + "/want.png").convert("RGB")
    end = time.time() + 3
    while True:
        box = ImageChops.difference(grab(w, h), want).getbbox()
        if box is None:
            return
        assert time.time() < end, f"{what}: the window differs in {box}"
        time.sleep(0.05)


def look(place, color=200, body="hello"):
    at = 40 + place % 8 * 32
    return LOOK % (f"position ({at}, {at})", color, body)


def memory(pid):
    for line in open(f"/proc/{pid}/smaps_rollup"):
        if line.startswith("Pss:"):
            return int(line.split()[1])


def cpu(pid):
    return time.clock_gettime((~pid << 3) | 2)


class Window:
    """Swen, on a file that holds only a desktop."""
    def __init__(self):
        self.file = TMP + "/desk.swen"
        with open(self.file, "w") as f:
            f.write(DESK % "")
        self.p = subprocess.Popen([SWEN, "run", self.file, "--size", "800x600"], env=ENV, stderr=subprocess.PIPE, text=True)
        line = self.p.stderr.readline()
        while "MESA" in line:
            line = self.p.stderr.readline()
        assert "apps connect at " in line, line
        self.path = line.split(" at ")[1].strip()
        time.sleep(0.8)

    def stop(self):
        self.p.send_signal(signal.SIGTERM)
        return self.p.wait(5)


def x11():
    x = ctypes.CDLL("libX11.so.6")
    x.XOpenDisplay.restype = ctypes.c_void_p
    x.XDefaultRootWindow.restype = ctypes.c_ulong
    x.XQueryTree.argtypes = [ctypes.c_void_p, ctypes.c_ulong] + [ctypes.c_void_p] * 4
    x.XGetWindowAttributes.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.c_void_p]
    d = ctypes.c_void_p(x.XOpenDisplay(DISPLAY.encode()))
    r, p, n = ctypes.c_ulong(), ctypes.c_ulong(), ctypes.c_uint()
    kids = ctypes.POINTER(ctypes.c_ulong)()
    x.XQueryTree(d, x.XDefaultRootWindow(d), ctypes.byref(r), ctypes.byref(p), ctypes.byref(kids), ctypes.byref(n))
    size = (ctypes.c_int * 40)()

    def area(w):
        x.XGetWindowAttributes(d, w, size)
        return size[2] * size[3]
    return x, d, ctypes.c_ulong(max((kids[i] for i in range(n.value)), key=area))


def drawing(w):
    a = App().open()
    expect("an app appears", [look(0)])
    a.batch(1, set_text("t", "changed"), set_property("r", "position", "(20, 40)"))
    assert a.result(1) == []
    expect("a batch shows", [look(0, body="changed").replace("(150, 50)", "(20, 40)")])
    a.batch(2, set_text("t", "changed"))
    assert a.result(2) == [], "a batch that changes nothing is reported too"
    c = App()
    c.send(OPEN, text('app { id 1 size (200, 100) nodes [ text { id 5 body "x" } ] }'))
    c.batch(1, set_text(5, "numbered"), set_text(6, "x"), set_text("5", "x"))
    assert c.result(1) == ["op 1 on 6: no such node", "op 2 on '5': no such node"]
    c.s.close()
    b = App().open(90, "second")
    both = [look(0, body="changed").replace("(150, 50)", "(20, 40)"), look(2, 90, "second")]
    expect("two apps", both)

    why = b.batch(3, set_text("nobody", "x"), set_position("a", 0, 0), set_property("a", "position", "(0, 0)"),
                  set_property("a", "z", "9"), set_property("a", "clip", "false"), op(10, "a"),
                  set_text("t", "third")) or b.result(3)
    assert len(why) == 6, why
    both[1] = look(2, 90, "third")
    expect("bad ops are skipped, the rest apply", both)

    # Resizing, and loading the desktop again, keep the apps.
    x, d, win = x11()
    x.XMoveResizeWindow(d, win, 0, 0, 700, 500)
    x.XFlush(d)
    expect("apps after a resize", both, 700, 500)
    x.XMoveResizeWindow(d, win, 0, 0, 800, 600)
    x.XFlush(d)
    expect("apps after a second resize", both)
    t = ctypes.CDLL("libXtst.so.6")
    x.XSetInputFocus(d, win, 1, 0)
    x.XFlush(d)
    time.sleep(0.2)
    with open(w.file, "w") as f:
        f.write((DESK % "").replace("44, 58, 72", "90, 20, 20"))
    key = x.XKeysymToKeycode(d, ctypes.c_ulong(ord("r")))
    t.XTestFakeKeyEvent(d, key, 1, 0)
    t.XTestFakeKeyEvent(d, key, 0, 0)
    x.XFlush(d)
    end = time.time() + 3
    while grab().getpixel((790, 590)) != (90, 20, 20):
        assert time.time() < end, "r did not load the desktop again"
        time.sleep(0.05)
    with open(w.file, "w") as f:
        f.write(DESK % "")
    t.XTestFakeKeyEvent(d, key, 1, 0)
    t.XTestFakeKeyEvent(d, key, 0, 0)
    x.XFlush(d)
    expect("apps after loading the desktop again", both)
    b.batch(4, set_text("t", "after"))
    assert b.result(4) == []
    both[1] = look(2, 90, "after")
    expect("changes after loading again", both)

    a.s.close()
    expect("an app that went", both[1:])
    b.send(CLOSE)
    assert b.cut_off()
    expect("an app that closed", [])

    p = subprocess.Popen([DEMO], env=dict(ENV, SWEN_SOCKET=w.path))
    time.sleep(1.5)
    assert grab().getpixel((250, 180)) != (44, 58, 72), "the demo shows"
    p.kill()
    p.wait()
    expect("an app that was killed", [])


def opening(w):
    def tries(markup, why):
        a = App()
        a.send(OPEN, text(markup))
        kind, body = a.read()
        assert kind == REJECTED and why in body.decode(errors="replace"), (markup[:60], body)
        a.batch(1, set_text("t", "x"))
        assert len(a.result(1)) == 1, "nothing was opened"
    tries("app { id a size (900, 10) }", "larger than the desktop")
    tries("app { size (90, 10) }", "needs an id")
    tries("desktop { size (90, 10) }", "expected 'app'")
    tries("app { id a size (90, 10) } app { id b size (1, 1) }", "unexpected text")
    tries("app { id a size (90, 10) nodes [ " + "container { nodes [ " * 5000, "nested too deeply")
    tries(bytes(range(256)) * 40, "unexpected character")
    a = App().open()
    a.send(OPEN, text("app { id b size (90, 10) }"))
    assert b"already open" in a.read()[1]
    a.s.close()
    expect("refused apps leave nothing", [])


def hostile(w):
    good = App().open()
    good.batch(1, set_text("t", "one"))
    good.result(1)
    before = grab()
    seed = random.Random(7)
    head = lambda n, k: struct.pack("<II", n, k)
    bad = [head(2**32 - 1, 3), head(1024 * 1024 + 1, 2), head(0, 0), head(0, 77), head(4, 1) + b"abcd", head(3, 3) + b"abc",
           head(12, BATCH) + struct.pack("<iii", 1, 1, 99), head(12, BATCH) + struct.pack("<iii", 1, 2**31 - 1, 1),
           head(8, BATCH) + struct.pack("<ii", 1, -1) + b"", head(9, BATCH) + struct.pack("<ii", 1, 0) + b"x",
           head(8, BATCH) + struct.pack("<ii", -5, 0), head(8, OPEN) + struct.pack("<I", 2**32 - 1) + b"abcd",
           head(8, HELLO) + struct.pack("<iI", VERSION - 1, 0), head(8, HELLO) + struct.pack("<iI", VERSION + 1, 0)]
    # A good op, then something that is not one.
    for tail in (b"x", b"\0" * 4, struct.pack("<i", 12), struct.pack("<iii", 2, 5, 0)[:-1]):
        body = struct.pack("<i", 1) + set_text("t", "abc") + tail
        bad.append(head(len(body), BATCH) + body)
    bad += [head(n, seed.choice([1, 2, 3])) + seed.randbytes(n) for n in (seed.randrange(1, 300) for _ in range(300))]
    ended = 0
    for m in bad:
        a = App(hello=False)
        a.s.sendall(m)
        a.s.shutdown(socket.SHUT_WR)
        ended += a.cut_off()
    assert ended == len(bad)
    # Valid ops with random bits flipped, from an app with nodes of its own.
    for i in range(300):
        a = App().open()
        body = bytearray(struct.pack("<i", 1) + set_text("t", "abc") + set_position("r", 5, 5)
                         + insert("a", 0, "rect { size (5, 5) }") + op(11, "a", text("text { id t }")))
        for _ in range(seed.randrange(1, 4)):
            body[seed.randrange(len(body))] ^= 1 << seed.randrange(8)
        a.send(BATCH, bytes(body))
        a.s.shutdown(socket.SHUT_WR)
        assert a.cut_off()
    # Half a message, then silence, holds up nobody.
    slow = App()
    slow.s.sendall(head(100, BATCH) + b"half")
    good.batch(2, set_text("t", "one"))
    assert good.result(2) == []
    # One that never reads what it is told is cut off.
    deaf = App()
    try:
        for i in range(200000):
            deaf.batch(i, op(10, "x" * 100))
        raise AssertionError("never cut off")
    except (BrokenPipeError, ConnectionResetError, socket.timeout) as e:
        assert not isinstance(e, socket.timeout), "blocked instead of cut off"
    slow.s.close()
    time.sleep(0.2)
    assert ImageChops.difference(before, grab()).getbbox() is None, "another app's picture changed"
    good.batch(3, set_text("t", "two"))
    assert good.result(3) == []
    good.s.close()
    expect("hostile apps leave nothing", [])


def crowd(w):
    # More than there are places for; the rest are turned away.
    many = [App(hello=False) for _ in range(300)]
    time.sleep(0.3)
    turned = 0
    for a in many:
        a.s.setblocking(False)
        try:
            turned += a.s.recv(1) == b""
        except BlockingIOError:
            pass
        except ConnectionResetError:
            turned += 1
    assert turned == 300 - 256, turned
    for a in many:
        a.s.close()
    time.sleep(0.2)

    def rounds(n):
        for i in range(n):
            a = App().open(i % 256, f"n {i}")
            a.batch(1, *(insert("a", 0, 'rect { size (5, 5) } text { body "some words" }') for _ in range(20)))
            a.result(1)
            a.s.close()
    rounds(300)
    before, files = memory(w.p.pid), len(os.listdir(f"/proc/{w.p.pid}/fd"))
    rounds(3000)
    after = memory(w.p.pid)
    print(f"  3000 connections: {before} -> {after} KB")
    assert after < before + 300, "memory grew"
    assert len(os.listdir(f"/proc/{w.p.pid}/fd")) <= files, "files left open"
    expect("a crowd leaves nothing", [])


def greed(w):
    """An app that takes all it can is stopped at its limits, and nobody notices."""
    good = App().open()
    many = "rect { size (5, 5) position (20, 60) background (0, 200, 0, 255) } " * 1000
    left = [memory(w.p.pid)]
    for turn in range(6):
        greedy = App().open(90)
        why = []
        for i in range(25):
            greedy.batch(i, insert("a", 0, many))
            why += greedy.result(i)
        assert len(why) == 6 and all("too many nodes" in x for x in why), why
        for i in range(25, 31):
            greedy.batch(i, set_text("t", "x" * 1000000))
            assert greedy.result(i) == [], "one text in place of another is no more"
        good.batch(turn * 2, set_text("t", "fine"))
        assert good.result(turn * 2) == []
        full = memory(w.p.pid)
        greedy.s.close()
        time.sleep(0.2)
        good.batch(turn * 2 + 1, set_text("t", "still fine"))
        assert good.result(turn * 2 + 1) == []
        left.append(memory(w.p.pid))
    print(f"  six apps in turn at their limits: up to {full} KB, left with {left} KB")
    # The first leaves some room in use for good; the others must add nothing.
    assert left[-1] < left[1] + 1000, "memory grows with each"
    assert left[-1] < 20000, "too much stays"
    good.s.close()
    expect("greed leaves nothing", [])


def fair(w):
    """One app that floods Swen does not hold up another."""
    good, flood = App().open(), App().open()
    child = os.fork()
    if child == 0:
        try:
            i = 0
            while True:
                flood.batch(i, set_text("t", f"n {i}"))
                flood.s.setblocking(False)
                try:
                    flood.s.recv(65536)
                except BlockingIOError:
                    pass
                flood.s.setblocking(True)
                i += 1
        finally:
            os._exit(0)
    took = []
    for i in range(100):
        began = time.monotonic()
        good.batch(i, set_text("t", f"g {i}"))
        good.result(i)
        took.append((time.monotonic() - began) * 1e3)
        time.sleep(0.005)
    os.kill(child, 9)
    os.waitpid(child, 0)
    good.s.close()
    flood.s.close()
    took.sort()
    print(f"  beside a flood: {took[50]:.1f} ms a change, {took[95]:.1f} ms at worst but for 5%")
    assert took[95] < 50, took[95]


def cost(w):
    apps = [App().open() for _ in range(10)]
    apps[0].batch(1, set_text("t", "x"))
    apps[0].result(1)
    time.sleep(0.5)
    a = cpu(w.p.pid)
    time.sleep(2)
    idle = cpu(w.p.pid) - a
    print(f"  ten idle apps: {idle * 1e3:.2f} ms CPU in 2 s")
    assert idle < 0.001
    took, a = [], cpu(w.p.pid)
    for i in range(200):
        began = time.monotonic()
        apps[0].batch(i + 2, set_text("t", f"n {i}"))
        apps[0].result(i + 2)
        took.append((time.monotonic() - began) * 1e3)
        time.sleep(0.005)
    took.sort()
    print(f"  a change: {(cpu(w.p.pid) - a) * 1e3 / 200:.2f} ms CPU in Swen, shown after {took[100]:.2f} ms")
    for x in apps:
        x.s.close()


def names(w):
    """A second Swen takes the next name; one that crashed leaves none behind."""
    assert w.path.endswith("/swen-0"), w.path
    b = Window()
    assert b.path.endswith("/swen-1"), b.path
    b.p.kill()
    b.p.wait()
    assert os.path.exists(b.path)
    b = Window()
    assert b.path.endswith("/swen-1"), "a dead Swen's name is taken over"
    b.stop()
    assert not os.path.exists(b.path), "the socket is removed"
    assert os.stat(w.path).st_mode & 0o777 == 0o600


TESTS = [names, drawing, opening, hostile, crowd, greed, fair, cost]
with tempfile.TemporaryDirectory(prefix="swen-") as TMP:
    r, w = os.pipe()
    server = subprocess.Popen(["Xvfb", "-displayfd", str(w), "-screen", "0", "800x600x24", "-nolisten", "tcp", "-noreset"],
                              pass_fds=[w], stderr=subprocess.DEVNULL)
    os.close(w)
    DISPLAY = ":" + os.read(r, 16).decode().strip()
    ENV = dict(os.environ, DISPLAY=DISPLAY, XDG_RUNTIME_DIR=TMP, SDL_VIDEODRIVER="x11", SDL_FRAMEBUFFER_ACCELERATION="0")
    ENV.pop("WAYLAND_DISPLAY", None)
    ENV.pop("SWEN_SOCKET", None)
    chosen = [t for t in TESTS if len(sys.argv) < 2 or t.__name__ in sys.argv[1:]]
    try:
        for t in chosen:
            window = Window()
            PATH = window.path
            try:
                t(window)
                assert window.p.poll() is None, "Swen stopped"
                assert window.stop() == 0, "Swen did not end well"
                print(t.__name__, "ok", flush=True)
            finally:
                if window.p.poll() is None:
                    window.p.kill()
    finally:
        server.terminate()
