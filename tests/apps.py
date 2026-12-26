#!/usr/bin/env python3
"""Tests apps against a running Swen, off screen: doxa run build.doxa -- apps

It speaks the protocol by itself, so that a mistake shared by both ends of
src/protocol.doxa shows, and it can break the rules.
"""
import ctypes, os, random, shutil, signal, socket, struct, subprocess, sys, tempfile, time
from PIL import Image, ImageChops, ImageGrab

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SWEN, DEMO, LAUNCHER = ROOT + "/bin/swen", ROOT + "/bin/swen-demo", ROOT + "/bin/swen-launcher"
HELLO, OPEN, BATCH, CLOSE = 1, 2, 3, 4
WELCOME, REJECTED, SHOWN, EVENT = 101, 102, 103, 104
PRESSED, RELEASED, MOVED, LEFT, SCROLLED, KEY, TYPED, FOCUSED = range(1, 9)
VERSION = 4
NODES, TEXT = 20000, 4 * 1024 * 1024
DESK = "root { system { %s } desktop { size ($screen_width, $screen_height) background (44, 58, 72, 255) } }"
LOOK = 'id a size (200, 100) %s background (%d, 90, 60, 255) nodes [ text { id t position (10, 10) body "%s" } rect { id r position (150, 50) size (100, 100) } ]'


def text(s):
    b = s if isinstance(s, bytes) else s.encode()
    return struct.pack("<I", len(b)) + b


class App:
    def __init__(self, hello=True, version=VERSION):
        self.events = []
        self.s = socket.socket(socket.AF_UNIX)
        self.s.connect(PATH)
        self.s.settimeout(5)
        if hello:
            self.send(HELLO, struct.pack("<i", version) + text("test"))
            assert self.read() == (WELCOME, struct.pack("<iiiii", version, 800, 600, NODES, TEXT))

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
            elif kind == EVENT:
                self.events.append(event(body))
            elif kind == SHOWN and struct.unpack("<i", body)[0] >= number:
                return why

    def heard(self, wait=0.15):
        """The events that came, once nothing more does."""
        self.s.settimeout(wait)
        try:
            while m := self.read():
                if m[0] == EVENT:
                    self.events.append(event(m[1]))
        except socket.timeout:
            pass
        self.s.settimeout(5)
        got, self.events = self.events, []
        return got

    def cut_off(self):
        while True:
            m = self.read()
            if m is None:
                return True


def event(body):
    """Which event, the node, and the details."""
    which, node = struct.unpack_from("<ii", body)
    rest = body[8:]
    if node == -1:
        size, = struct.unpack_from("<i", rest)
        node, rest = rest[4:4 + size].decode(), rest[4 + size:]
    if which == TYPED:
        assert struct.unpack_from("<i", rest)[0] == len(rest) - 4
        return which, node, rest[4:].decode()
    shape = {PRESSED: "<ddii", RELEASED: "<ddii", MOVED: "<dd", LEFT: "<", SCROLLED: "<dddd", KEY: "<iiii", FOCUSED: "<i"}[which]
    return (which, node) + struct.unpack(shape, rest)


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
        # Its own only: a share of a library would change as others come and go.
        if line.startswith("Anonymous:"):
            return int(line.split()[1])


def cpu(pid):
    return time.clock_gettime((~pid << 3) | 2)


class Window:
    """Swen, on a file that holds only a desktop."""
    def __init__(self, desk=None, pause=0.8):
        self.file = TMP + ("/fixed.swen" if desk else "/desk.swen")
        with open(self.file, "w") as f:
            f.write(desk or DESK % "")
        self.p = subprocess.Popen([SWEN, "run", self.file, "--size", "800x600", "--launcher", LAUNCHER], env=ENV, stderr=subprocess.PIPE, text=True)
        line = self.p.stderr.readline()
        while "MESA" in line:
            line = self.p.stderr.readline()
        assert "apps connect at " in line, line
        self.path = line.split(" at ")[1].strip()
        time.sleep(pause)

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


class User:
    """Someone with a mouse and a keyboard."""
    def __init__(self):
        self.x, self.d, win = x11()
        self.t = ctypes.CDLL("libXtst.so.6")
        self.x.XKeysymToKeycode.argtypes = [ctypes.c_void_p, ctypes.c_ulong]
        self.x.XSetInputFocus(self.d, win, 1, 0)
        self.flush()
        time.sleep(0.2)

    def flush(self):
        self.x.XSync(self.d, 0)

    def move(self, x, y):
        self.t.XTestFakeMotionEvent(self.d, -1, x, y, 0)
        self.flush()

    def button(self, down, which=1):
        self.t.XTestFakeButtonEvent(self.d, which, down, 0)
        self.flush()

    def click(self, x, y, which=1):
        self.move(x, y)
        self.button(1, which)
        self.button(0, which)

    def key(self, sym, down=None):
        code = self.x.XKeysymToKeycode(self.d, sym if isinstance(sym, int) else ord(sym))
        for state in (1, 0) if down is None else (down,):
            self.t.XTestFakeKeyEvent(self.d, code, state, 0)
        self.flush()

    def shortcut(self, sym):
        for k in (CONTROL, ALT):
            self.key(k, 1)
        self.key(sym)
        for k in (ALT, CONTROL):
            self.key(k, 0)


CONTROL, ALT, SHIFT, ESCAPE, TAB_KEY, RETURN = 0xffe3, 0xffe9, 0xffe1, 0xff1b, 0xff09, 0xff0d
SETTLED = 0.6  # a press does nothing where an app has just appeared


def listener(name, events="press, move, scroll, keys", extra="", background="(90, 90, 60, 255)", size=(200, 100), nodes=""):
    a = App()
    a.send(OPEN, text(f"app {{ id {name} size ({size[0]}, {size[1]}) background {background} events ({events}) {extra} nodes [ {nodes} ] }}"))
    a.batch(0)
    assert a.result(0) == []
    return a


def keys(events):
    return [(e[3], e[5]) for e in events if e[0] == KEY]


def typed(events):
    return "".join(e[2] for e in events if e[0] == TYPED)


def corner(user, a):
    """Where an app is on the desktop: Swen does not say, but a press does."""
    time.sleep(SETTLED)
    a.heard()
    for at in range(8):
        p = 40 + at * 32
        user.click(p + 100, p + 90)
        got = [e for e in a.heard(0.1) if e[0] in (PRESSED, RELEASED)]
        if got:
            while got[-1][0] != RELEASED:
                got += [e for e in a.heard(0.1) if e[0] == RELEASED]
            return p + 100 - int(got[0][2]), p + 90 - int(got[0][3])
    raise AssertionError("not found")


def input_(w):
    user = User()
    user.move(790, 590)
    a = listener("a", nodes='rect { id 7 position (10, 10) size (50, 50) events (press) nodes [ rect { size (20, 20) } ] }')
    ax, ay = corner(user, a)
    a.heard()

    # Pointer: where, on what, and only what was asked for.
    user.move(ax + 15, ay + 16)
    assert a.heard()[-1] == (MOVED, "a", 15.0, 16.0)
    user.button(1)
    user.move(ax + 30, ay + 30)
    user.button(0)
    got = a.heard()
    assert got[0] == (PRESSED, 7, 15.0, 16.0, 1, 0), got
    # Movement comes once a frame, so the last of it may come after.
    assert [e for e in got if e[0] != MOVED][-1] == (RELEASED, 7, 30.0, 30.0, 1, 0), got
    # A drag is the app's to the end, wherever it goes.
    user.button(1)
    user.move(ax + 300, ay - 20)
    time.sleep(0.1)
    user.button(0)
    got = a.heard()
    assert (MOVED, "a", 300.0, -20.0) in got and (RELEASED, "a", 300.0, -20.0, 1, 0) in got, got
    user.move(ax + 301, ay - 20)
    assert a.heard() == [(LEFT, "a")]
    user.move(780, 580)
    assert a.heard() == [], "what happens elsewhere is not its business"
    user.move(ax + 15, ay + 15)
    user.button(1, 5)
    user.button(0, 5)
    got = [e for e in a.heard() if e[0] == SCROLLED]
    assert len(got) == 1 and got[0][1] == "a" and got[0][5] == 1.0, got

    # A thousand reports of the mouse in a moment are a few events.
    for i in range(1000):
        user.t.XTestFakeMotionEvent(user.d, -1, ax + i % 150, ay + 20, 0)
    user.flush()
    got = a.heard()
    assert 0 < len(got) < 100 and got[-1][2] == 999 % 150, len(got)

    # Keyboard: the app has it since it was pressed.
    user.key("h")
    user.key(SHIFT, 1)
    user.key("i")
    user.key(SHIFT, 0)
    user.key(RETURN)
    got = a.heard()
    assert typed(got) == "hI", got
    assert keys(got)[:2] == [(ord("h"), 1), (ord("h"), 0)] and (13, 1) in keys(got), got
    # `r` and escape are the app's now, and Swen's shortcuts are not.
    user.key("r")
    user.key(ESCAPE)
    assert (27, 1) in keys(a.heard()) and w.p.poll() is None
    user.shortcut("r")
    time.sleep(0.4)
    got = keys(a.heard())
    assert ord("r") not in [k for k, _ in got], got
    user.key("x")
    assert typed(a.heard()) == "x", "it has the keyboard still, with the desktop loaded again"
    a.s.close()


def spying(w):
    """What is typed or clicked reaches the app it is meant for and no other."""
    user = User()
    user.move(790, 590)
    a = listener("a")
    ax, ay = corner(user, a)
    got = a.heard()
    assert (FOCUSED, "a", 1) not in got
    # An app cannot take the keyboard by opening, hiding, showing or asking.
    b = listener("b")
    b.batch(1, op(7, "b", struct.pack("<i", 0)), op(7, "b", struct.pack("<i", 1)), set_property("b", "events", "(keys)"),
            set_property("b", "events", "(press, move, scroll, keys)"))
    assert b.result(1) == []
    user.key("s")
    assert typed(a.heard()) == "s" and b.heard() == []

    # A key that is down when the keyboard changes hands stays with neither.
    bx, by = corner(user, b)
    assert (FOCUSED, "a", 0) in a.heard() and b.heard() == []
    user.key("p", 1)
    assert typed(b.heard()) == "p"
    user.click(ax + 5, ay + 5)  # the part of `a` that `b` leaves free
    assert (FOCUSED, "b", 0) in b.heard()
    time.sleep(0.8)  # the X server repeats held keys
    user.key("p", 0)
    got = a.heard()
    assert (FOCUSED, "a", 1) in got and not typed(got) and not keys(got), got
    assert b.heard() == []
    user.key("q")
    assert typed(a.heard()) == "q"

    # Nobody inherits the keyboard, or the button that is held.
    a.heard()
    user.move(ax + 5, ay + 5)
    user.button(1)
    a.s.close()
    time.sleep(0.2)
    user.move(bx + 100, by + 50)
    user.button(0)
    user.key("z")
    assert [e for e in b.heard() if e[0] != MOVED] == []

    # The way out, whatever an app does.
    corner(user, b)
    b.heard()
    before = []
    for i in range(30):  # tapped faster than Swen looks
        user.shortcut(ESCAPE)
        got = b.heard(0.05)
        end = time.time() + 3
        while (FOCUSED, "b", 0) not in got:
            got += b.heard(0.05)
            assert time.time() < end, (i, got, before)
        before = got
        assert 27 not in [k for k, _ in keys(got)], got
        user.click(bx + 100, by + 50)
    user.shortcut(ESCAPE)
    b.heard()
    user.key("z")
    assert b.heard() == []
    c = listener("c")
    user.shortcut(TAB_KEY)
    got_b, got_c = b.heard(), c.heard()
    assert ((FOCUSED, "b", 1) in got_b) != ((FOCUSED, "c", 1) in got_c), "tab gives one app the keyboard"
    user.shortcut(TAB_KEY)
    got_b, got_c = b.heard(), c.heard()
    assert (FOCUSED, "b", 1) in got_b or (FOCUSED, "c", 1) in got_c, "and then the other"
    user.shortcut(ESCAPE)
    # An app that never asked is told nothing.
    d = listener("d", events="")
    time.sleep(SETTLED)
    for at in range(8):
        user.click(40 + at * 32 + 190, 40 + at * 32 + 90)
        user.key("k")
    assert d.heard() == []
    for x in (b, c, d):
        x.s.close()


def jacking(w):
    """No app gets a press that the user meant for something else."""
    user = User()
    user.move(790, 590)
    # Apps are placed in steps. The last is below and to the right of where any
    # app of 560 by 360 begins, so that each of those covers it.
    while True:
        a = listener("a")
        ax, ay = corner(user, a)
        if ax == 264:
            break
        a.s.close()
    a.heard()
    presses = lambda x: [e for e in x.heard() if e[0] in (PRESSED, RELEASED)]

    def over(**look):
        """An app that covers `a`."""
        x = listener("evil", size=(560, 360), **look)
        return x
    # One that cannot be seen gets nothing, and passes nothing on.
    for look in ({"background": "(0, 0, 0, 0)"}, {"background": "(0, 0, 0, 100)"}, {"extra": "opacity 0.01"},
                 {"background": "(0, 0, 0, 0)", "nodes": "rect { id 1 size (560, 360) background (9, 9, 9, 255) events (press) opacity 0.01 }"}):
        evil = over(**look)
        time.sleep(SETTLED)
        user.click(ax + 190, ay + 90)
        user.key("k")
        got = evil.heard(), presses(a)
        assert got == ([], []), (look, got)
        evil.s.close()
        time.sleep(SETTLED)
    # One that can be seen, but lets clicks through to what it hides.
    evil = App()
    evil.send(OPEN, text("app { id evil size (560, 360) background (9, 9, 9, 255) hittest false }"))
    evil.batch(1, set_property("evil", "hittest", "false"))
    assert evil.result(1) == ["op 0 on 'evil': clicks cannot go through an app"]
    time.sleep(SETTLED)
    user.click(ax + 190, ay + 90)
    assert presses(a) == []
    evil.s.close()
    time.sleep(SETTLED)
    # One that appears under the pointer just before the press, in any way.
    user.move(ax + 190, ay + 90)
    evil = over(events="press")
    user.button(1)
    user.button(0)
    assert presses(evil) == [] and presses(a) == [], "just opened"
    time.sleep(SETTLED)
    user.click(ax + 190, ay + 90)
    assert len(presses(evil)) == 2, "seen for a while"
    for hide, show in ((op(7, "evil", struct.pack("<i", 0)), op(7, "evil", struct.pack("<i", 1))),
                       (op(5, "evil", struct.pack("<dd", 5, 5)), op(5, "evil", struct.pack("<dd", 560, 360))),
                       (set_property("evil", "opacity", "0"), set_property("evil", "opacity", "1")),
                       (op(2, "evil", struct.pack("<I", 0)), op(2, "evil", struct.pack("<I", 0x090909ff)))):
        evil.batch(1, hide)
        evil.result(1)
        time.sleep(SETTLED)
        evil.batch(2, show)
        evil.result(2)
        user.click(ax + 190, ay + 90)
        assert presses(evil) == [], "just shown"
        time.sleep(SETTLED)
        user.click(ax + 190, ay + 90)
        assert len(presses(evil)) == 2
    # One that goes just before the second press of a pair.
    a.heard()
    user.click(ax + 190, ay + 90)
    evil.s.close()
    time.sleep(0.1)
    user.click(ax + 190, ay + 90)
    assert presses(a) == [], "just uncovered"
    time.sleep(SETTLED)
    user.click(ax + 190, ay + 90)
    assert len(presses(a)) == 2

    # The one with the keyboard has a frame that others cannot cover.
    frame = lambda: grab().getpixel((ax - 1, ay + 50))
    assert frame() == (103, 182, 255), frame()
    evil = over()
    evil.batch(1)
    evil.result(1)
    assert frame() == (103, 182, 255), "covered"
    evil.s.close()
    a.s.close()
    expect("nothing is left", [])


def launching(w):
    """control+alt+space starts the launcher, and it starts a program."""
    user = User()
    user.move(790, 590)
    a = listener("a")
    corner(user, a)
    user.key("a")
    assert typed(a.heard()) == "a"
    done = TMP + "/done"
    with open(TMP + "/zz-swen-try", "w") as f:
        f.write(f'#!/bin/sh\nls -l /proc/self/fd > {done}.fds; grep SigBlk /proc/self/status > {done}.held; echo "$SWEN_FD" > {done}\n')
    os.chmod(f.name, 0o755)
    # Without a pause: what is typed before it is there must not go to `a`.
    user.shortcut(" ")
    for k in "ZZ try":
        user.key(SHIFT, 1) if k == "Z" else None
        user.key(k)
        user.key(SHIFT, 0) if k == "Z" else None
    time.sleep(1)
    grab().save(os.environ.get("SHOT", TMP + "/launcher.png"))
    assert typed(a.heard()) == "", "the app from before hears nothing"
    user.key(RETURN)
    end = time.time() + 5
    while not os.path.exists(done) or not open(done).read():
        assert time.time() < end, "the program did not start"
        time.sleep(0.05)
    assert open(done).read() == "\n", "the connection is not passed on"
    assert int(open(done + ".held").read().split()[1], 16) == 0, "it can be stopped as usual"
    assert "socket" not in open(done + ".fds").read(), open(done + ".fds").read()
    time.sleep(0.3)
    a.heard()
    # Escape ends it, and the keyboard goes to nobody by itself.
    user.shortcut(" ")
    time.sleep(0.5)
    user.key(ESCAPE)
    user.key("b")
    time.sleep(0.3)
    assert typed(a.heard()) == "" and w.p.poll() is None
    children = open(f"/proc/{w.p.pid}/task/{w.p.pid}/children").read()
    assert children == "", "nothing is left to wait for"
    a.s.close()


def sandbox(w):
    """An app needs the socket and nothing else: no files, network or other processes."""
    if not shutil.which("bwrap"):
        return print("  bwrap is not installed; skipped")
    p = subprocess.Popen(["bwrap", "--unshare-all", "--die-with-parent", "--clearenv", "--ro-bind", "/usr/lib", "/usr/lib",
                          "--symlink", "usr/lib", "/lib", "--symlink", "usr/lib", "/lib64", "--ro-bind", DEMO, "/app",
                          "--bind", w.path, "/swen", "--setenv", "SWEN_SOCKET", "/swen", "/app"], env=ENV)
    time.sleep(1.5)
    assert p.poll() is None, "it ended"
    assert grab().getbbox() and any(grab().getpixel((40 + i * 32 + 200, 40 + i * 32 + 90)) != (44, 58, 72) for i in range(8)), "it does not show"
    p.kill()
    p.wait()
    expect("nothing is left", [])


def deaf(w):
    """An app that has the keyboard and never reads costs little, then its place."""
    user = User()
    user.move(790, 590)
    a = listener("a")
    corner(user, a)
    b = App().open()
    before, code = memory(w.p.pid), user.x.XKeysymToKeycode(user.d, ord("k"))
    for i in range(1, 401):
        for _ in range(100):
            user.t.XTestFakeKeyEvent(user.d, code, 1, 0)
            user.t.XTestFakeKeyEvent(user.d, code, 0, 0)
        user.flush()
        # Fill the unread queue in large bursts. Use smaller bursts after
        # halfway so SDL's event queue has already reached its working size.
        if i % (40 if i <= 200 else 20) == 0:
            b.batch(i, set_text("t", f"{i}"))
            assert b.result(i) == []
        if i == 200:
            half = memory(w.p.pid)
    after = memory(w.p.pid)
    print(f"  40000 keys unread: {before} -> {half} -> {after} KB")
    # What the app leaves unread, and SDL's queue, which has an end too.
    assert after < before + 8000 and after < half + 100, "memory grew"
    assert a.cut_off()
    b.batch(1000, set_text("t", "hello"))
    assert b.result(1000) == [], "others go on"
    b.s.close()
    expect("nothing is left", [])


def scrolling(w):
    """Rows retain their own styles and ids even across several ops in a batch."""
    def rows(a, b, c):
        return ('id page position (40, 40) size (300, 140) background (60, 70, 80, 255) nodes [ '
                f'text {{ id 1 text_size 12 body "{a}" }} '
                f'text {{ id 2 position (0, 30) text_size 22 body "{b}" }} '
                f'text {{ id 3 position (0, 70) text_size 22 body "{c}" }} ]')

    def shift(line, count=3):
        return op(12, 1, text(line) + struct.pack("<i", count))

    a = App()
    a.send(OPEN, text("app { " + rows("first", "b", "third") + " }"))
    a.batch(1, shift("longer bottom line"))
    assert a.result(1) == []
    expect("different row sizes", [rows("b", "third", "longer bottom line")])
    a.batch(2, shift("next"), shift(""), set_text(2, "edit"))
    assert a.result(2) == []
    expect("coalesced scrolls", [rows("longer bottom line", "edit", "")])
    a.batch(3, shift("bad", 4), set_text(3, "after"))
    assert a.result(3) == ["op 0 on 1: scroll needs consecutive text siblings"]
    expect("rejected scroll is atomic", [rows("longer bottom line", "edit", "after")])

    old = App(version=3).open()
    old.batch(1, set_text("t", "legacy"))
    assert old.result(1) == []
    old.batch(2, shift("unsupported"))
    assert old.cut_off()
    a.batch(4, shift("last"))
    assert a.result(4) == []
    expect("independent versions", [rows("edit", "after", "last")])
    a.s.close()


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
    for wrong in ("press", "(press press)", "(press, press)", "(nothing)", "(press,", "(8)"):
        tries("app { id a size (90, 10) events %s }" % wrong, "expected")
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
           head(8, HELLO) + struct.pack("<iI", VERSION - 2, 0), head(8, HELLO) + struct.pack("<iI", VERSION + 1, 0)]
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
    end = time.time() + 3  # Swen may not have seen the last one go
    while len(os.listdir(f"/proc/{w.p.pid}/fd")) > files:
        assert time.time() < end, "files left open"
        time.sleep(0.05)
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


def leaving(w):
    """Large apps that close one after the other leave as little as if all went at once."""
    before = memory(w.p.pid)
    many = [App().open(90) for _ in range(10)]
    for i in range(4):
        for a in many:
            a.batch(i, insert("a", 0, f'text {{ body "{"x" * 1000000}" }}'))
        for a in many:
            assert a.result(i) == []
    full = memory(w.p.pid)
    for a in many[1:]:
        a.s.close()
    time.sleep(0.6)
    many[0].batch(9, set_text("t", "the last one"))
    assert many[0].result(9) == []
    many[0].s.close()
    time.sleep(0.6)
    after = memory(w.p.pid)
    print(f"  ten apps with 40 MB of text: {before} -> {full} -> {after} KB")
    assert after < before + 4000, "too much stays"
    expect("those that leave leave nothing", [])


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


def resizing(w):
    """Swen draws into the window's own memory, which goes when the window changes."""
    x, d, win = x11()
    r = random.Random(7)
    a = App().open()
    number = 0
    for i in range(150):
        x.XMoveResizeWindow(d, win, 0, 0, r.randint(200, 800), r.randint(200, 600))
        x.XFlush(d)
        for _ in range(r.randint(0, 3)):
            number += 1
            a.batch(number, set_text("t", f"n {number}"), set_property("r", "background", f"({number % 200}, 9, 9, 255)"))
            assert a.result(number) == []
        time.sleep(r.choice([0, 0, 0.002, 0.02]))
    a.batch(9999, set_text("t", "hello"), set_property("r", "background", "(0, 0, 0, 0)"))
    assert a.result(9999) == []
    for size in (640, 480), (800, 600):
        x.XMoveResizeWindow(d, win, 0, 0, *size)
        x.XFlush(d)
        expect("after many sizes", [look(0)], *size)
    a.s.close()
    w.p.send_signal(signal.SIGSTOP)  # out of the way
    x.XUnmapWindow(d, win)
    x.XFlush(d)

    # A desktop that keeps its size no longer fits, and fits again.
    global PATH
    fixed = Window((DESK % "").replace("$screen_width, $screen_height", "800, 600"))
    try:
        PATH, before = fixed.path, PATH
        x, d, win = x11()
        a = App().open()
        expect("a desktop with a size", [look(0)])
        for i, size in enumerate([(500, 300), (800, 600), (640, 500), (800, 600), (800, 600)]):
            x.XMoveResizeWindow(d, win, 0, 0, *size)
            x.XFlush(d)
            if i % 2 == 0:
                a.batch(i, set_text("t", f"size {i}"))
                assert a.result(i) == []
            # The part of a full picture that the window has room for.
            whole = [look(0, body=f"size {i // 2 * 2}")]
            with open(TMP + "/part.swen", "w") as f:
                f.write((DESK % ("app { " + whole[0] + " }")).replace("$screen_width, $screen_height", "800, 600"))
            subprocess.run([SWEN, "shot", f.name, TMP + "/part.png"], check=True)
            want = Image.open(TMP + "/part.png").convert("RGB").crop((0, 0, *size))
            end = time.time() + 3
            while ImageChops.difference(grab(*size), want).getbbox():
                assert time.time() < end, f"a window of {size} around a fixed desktop"
                time.sleep(0.05)
        a.s.close()
        assert fixed.stop() == 0
    finally:
        PATH = before
        if fixed.p.poll() is None:
            fixed.p.kill()
        w.p.send_signal(signal.SIGCONT)


def stopping(w):
    """A signal to stop is not missed, also when it comes just as Swen falls asleep."""
    for i in range(20):
        b = Window(pause=0.15)
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.connect(b.path)
        time.sleep(0.02)
        s.close()
        end = time.perf_counter() + i * 1e-5
        while time.perf_counter() < end:
            pass
        assert b.stop() == 0
    blocked = next(line for line in open(f"/proc/{w.p.pid}/status") if line.startswith("SigBlk"))
    assert int(blocked.split()[1], 16) & (1 << 14) == 0, "asleep, it hears signals"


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


TESTS = [names, input_, spying, jacking, launching, sandbox, deaf, drawing, scrolling, resizing, opening, hostile, crowd, greed, leaving, fair, cost, stopping]
with tempfile.TemporaryDirectory(prefix="swen-") as TMP:
    r, w = os.pipe()
    # A display of its own: looking for a free one, Xvfb takes that of a desktop that
    # runs under Hyprland, and removes its socket at the end.
    server = subprocess.Popen(["Xvfb", f":{100 + os.getpid() % 20000}", "-displayfd", str(w), "-screen", "0", "800x600x24", "-nolisten", "tcp", "-noreset"],
                              pass_fds=[w], stderr=subprocess.DEVNULL)
    os.close(w)
    DISPLAY = ":" + os.read(r, 16).decode().strip()
    ENV = dict(os.environ, DISPLAY=DISPLAY, XDG_RUNTIME_DIR=TMP, SDL_VIDEODRIVER="x11", SDL_FRAMEBUFFER_ACCELERATION="0",
               PATH=TMP + ":" + os.environ["PATH"])
    ENV.pop("WAYLAND_DISPLAY", None)
    ENV.pop("SWEN_SOCKET", None)
    # So that a test that is stopped from outside takes its programs along.
    signal.signal(signal.SIGTERM, signal.default_int_handler)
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
