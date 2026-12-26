#!/usr/bin/env python3
"""Tries to break the architecture, not a feature. Build swen first, then: tests/storm.py

The claim: what happened to Swen leaves no trace. After any abuse it must equal one that
was just started with the same scene, in its picture, its memory, its speed and in what it
refuses. And while it is abused, a small app that behaves must not notice.

The storm: three desktops at once, X11 with a user, Wayland at scale 1 with pages that the
GPU reads in place, and at scale 2 with pages that are copied. On each,
apps change random trees and keep a model of what Swen should hold, invalid ops included.
Beside them others flood, crash in the middle of a message, send garbage, take all they
can and never read. Every few seconds all pause, and the screen is compared with
`swen shot` of the models, which starts from nothing.

The full house: 200,000 nodes and 64 MB of text, the most that Swen lets apps have, and
then the worst that apps can do from there. A metronome notes every freeze.

--seconds makes the storm longer; from 100 on it also looks for leaks. Seeds are printed; the timing differs from run to run.
"""
import argparse, contextlib, ctypes, multiprocessing, os, random, re, select, signal, socket, struct, subprocess, sys, tempfile, time, traceback
from multiprocessing import connection
from pathlib import Path
from PIL import Image, ImageChops, ImageGrab

ROOT = Path(__file__).resolve().parents[1]
SWEN = str(ROOT / "bin/swen")
sys.path.insert(0, str(ROOT / "compare"))
import terminal

HELLO, OPEN, BATCH = 1, 2, 3
WELCOME, REJECTED, SHOWN, EVENT = 101, 102, 103, 104
FOCUSED = 8
(SET_TEXT, SET_BACKGROUND, SET_FOREGROUND, SET_POSITION, SET_SIZE, SET_TRANSFORM, SET_VISIBILITY,
 SET_PROPERTY, INSERT, REMOVE, REPLACE, SCROLL_TEXT) = range(1, 13)
DESK = "root { system { %s } desktop { size (%s) background (44, 58, 72, 255) } }"

# What must hold. Chosen before the first run: a freeze of a tenth of a second is one that
# a person sees, and two frames are what an app waits for that comes just too late.
FREEZE_MS = 100
USUAL_MS = 34
# In place of what a fresh Swen needs for the same change, and holds beside the same app.
SLOWER = 1.25
LEFTOVER_KB = 6000
# These two were corrected after the first runs. Hundreds of fonts, sizes and turns leave
# caches behind, which were full at 14 to 32 MB and stayed so for 600,000 ops. Until they
# are full, for up to a minute, memory does grow: only a longer storm can tell a leak.
CACHES_KB = 32000
WARM = 15
GROWTH_KB = 2000
# Swen keeps up to four pages to draw on, each an open file.
PAGES = 4
# Cairo rounds a partial repaint differently, as in src/tests/paint_test.doxa. There 4 is
# enough; here more layers lie on each other. In one scene 1,500 partial repaints were up
# to 11 off.
SHADES = 12


def text(s):
    b = s.encode()
    return struct.pack("<I", len(b)) + b


def op(code, node, tail=b""):
    return struct.pack("<ii", code, node) + tail


class App:
    """A connection. `slot` is how many came before it, which decides where Swen puts it."""
    def __init__(self, world, patience=30):
        self.world = world
        self.s = socket.socket(socket.AF_UNIX)
        self.s.settimeout(patience)
        self.s.connect(world.path)
        self.slot = world.arrivals.value
        world.arrivals.value += 1
        self.number = 0
        self.refused = {}
        self.send(HELLO, struct.pack("<i", 4) + text("storm"))
        kind, _ = self.read()
        assert kind == WELCOME, kind

    def send(self, kind, body=b""):
        self.s.sendall(struct.pack("<II", len(body), kind) + body)

    def exactly(self, n):
        b = b""
        while len(b) < n:
            more = self.s.recv(n - len(b))
            if not more:
                raise ConnectionResetError("Swen closed the connection")
            b += more
        return b

    def read(self):
        size, kind = struct.unpack("<II", self.exactly(8))
        return kind, self.exactly(size)

    def batch(self, *ops):
        self.number += 1
        self.send(BATCH, struct.pack("<i", self.number) + b"".join(ops))

    def shown(self):
        """Waits until the last batch is on the screen, and counts the complaints."""
        while True:
            kind, body = self.read()
            if kind == REJECTED:
                n, = struct.unpack_from("<i", body)
                self.refused.setdefault(n, []).append(body[8:].decode(errors="replace"))
            elif kind == SHOWN and struct.unpack("<i", body)[0] >= self.number:
                return


# ---- a model of what Swen should hold

class Node:
    def __init__(self, kind, number):
        self.kind, self.number, self.parent, self.nodes = kind, number, None, []
        self.set = {}

    def markup(self):
        inside = " ".join(f"{k} {v}" for k, v in self.set.items())
        nodes = f" nodes [ {' '.join(n.markup() for n in self.nodes)} ]" if self.nodes else ""
        return f"{self.kind} {{ id {self.number} {inside}{nodes} }}"

    def all(self):
        yield self
        for n in self.nodes:
            yield from n.all()

    def depth(self):
        return 0 if self.parent is None else 1 + self.parent.depth()


def pair(*v):
    return "(" + ", ".join(repr(x) for x in v) + ")"


WORDS = ["storm", "gy", "a", "Swen holds", "0123456789", "WWWiii", "né à Łódź", "привет", "{ } [ ] ( )", "", "  two  spaces "]


class Model:
    """An app's tree. Each change is made here and put in words for Swen."""
    def __init__(self, rng):
        self.r = rng
        self.root = Node("app", 0)
        self.root.set = {"size": pair(rng.randint(120, 400), rng.randint(60, 140)), "background": self.color(), "radius": rng.choice(["0", "0", "9"]),
                         "events": rng.choice(["(keys)", "(press, move, scroll, keys)"])}
        self.ids = {0: self.root}
        for _ in range(rng.randint(3, 12)):
            self.put(self.root, [self.tree(set())], -1)

    def color(self):
        r = self.r
        return pair(r.randrange(256), r.randrange(256), r.randrange(256), r.choice([255, 255, 255, 128, 40, 0]))

    def place(self):
        r = self.r
        step = r.choice([1, 1, 1, 4])  # some lie between pixels
        return pair(r.randrange(-40 * step, 320 * step) / step, r.randrange(-30 * step, 130 * step) / step)

    def size(self):
        return pair(float(self.r.randint(1, 160)), float(self.r.randint(1, 90)))

    def matrix(self):
        r = self.r
        return r.choice([pair(1.0, 0.0, 0.0, 1.0, float(r.randrange(-20, 90)), float(r.randrange(-20, 60))),
                         pair(*(r.randrange(-12, 13) / 8 for _ in range(4)), float(r.randrange(90)), float(r.randrange(60)))])

    def body(self):
        return " ".join(self.r.choice(WORDS) for _ in range(self.r.randint(0, 5)))

    def value(self, key):
        r = self.r
        return {"position": self.place, "size": self.size, "background": self.color, "color": self.color, "matrix": self.matrix,
                "body": lambda: f'"{self.body()}"', "radius": lambda: str(r.choice([0, 3, 7.5, 20])), "text_size": lambda: str(r.randrange(12, 60) / 2),
                "opacity": lambda: str(r.randrange(9) / 8), "z": lambda: str(r.randint(-2, 2)), "visible": lambda: r.choice(["true", "true", "false"]),
                "clip": lambda: r.choice(["true", "false"])}[key]()

    KEYS = {"rect": ["position", "size", "background", "radius", "opacity", "z", "visible", "clip"],
            "text": ["position", "body", "color", "text_size", "opacity", "z", "visible"],
            "container": ["position", "size", "opacity", "z", "visible", "clip"],
            "transform": ["position", "matrix", "opacity", "z", "visible"]}

    def tree(self, taken, depth=0, free=None):
        """A few new nodes. Ids come back soon after they are gone."""
        r = self.r
        kind = r.choice(["rect", "rect", "text", "text", "container", "transform"])
        n = None
        while n is None or n in taken or (n in self.ids and n not in (free or ())):
            n = r.randrange(1, 600)
        taken.add(n)
        node = Node(kind, n)
        always = {"rect": ["position", "size", "background"], "text": ["position", "body", "color"], "container": ["position", "size"], "transform": ["matrix"]}[kind]
        for key in self.KEYS[kind]:
            if key in always or r.random() < .15:
                node.set[key] = self.value(key)
        if kind != "text" and depth < 4:
            if r.random() < .3:  # lines of text, as for ScrollText
                for i in range(r.randint(2, 9)):
                    line = Node("text", next(k for k in range(600, 10000) if k not in taken and k not in self.ids))
                    taken.add(line.number)
                    line.set = {"position": pair(0.0, i * 14.0), "body": f'"{self.body()}"', "color": self.color(), "text_size": "11"}
                    self.join(node, line)
            else:
                for _ in range(r.choice([0, 0, 1, 1, 2, 3])):
                    self.join(node, self.tree(taken, depth + 1, free))
        return node

    @staticmethod
    def join(parent, node):
        node.parent = parent
        parent.nodes.append(node)

    def put(self, parent, nodes, index):
        at = len(parent.nodes) if index < 0 else index
        parent.nodes[at:at] = nodes
        for top in nodes:
            top.parent = parent
            self.ids.update((n.number, n) for n in top.all())

    def drop(self, node):
        node.parent.nodes.remove(node)
        for n in node.all():
            del self.ids[n.number]

    def change(self):
        """One op, and whether Swen should take it."""
        r = self.r
        n = r.choice(list(self.ids.values()))
        x = r.random()
        if len(self.ids) > 220:
            x = .56
        if x < .1:
            return self.wrong(n)
        if x < .5:
            return self.restyle(n)
        if x < .6:
            if n is self.root:
                return op(REMOVE, 0), False
            self.drop(n)
            return op(REMOVE, n.number), True
        if x < .75:
            if n.depth() > 8:
                n = self.root
            new, at, taken = [], r.choice([-1, 0, 1, 3, 1000]), set()
            for _ in range(r.randint(1, 3)):
                new.append(self.tree(taken))
            words = op(INSERT, n.number, text(" ".join(x.markup() for x in new)) + struct.pack("<i", at))
            if n.kind == "text":
                return words, False
            self.put(n, new, at)
            return words, True
        if x < .82:
            if n is self.root or n.depth() > 8 or n.kind == "text":
                return op(REPLACE, n.number, text("rect { size (0, 5) }")), False
            old = {k.number for k in n.all()} - {n.number}
            taken = set()
            new = [self.tree(taken, 1, old) for _ in range(r.randint(0, 4))]
            for k in list(n.nodes):
                self.drop(k)
            self.put(n, new, -1)
            return op(REPLACE, n.number, text(" ".join(x.markup() for x in new))), True
        lines = [k for k in self.ids.values() if k.kind == "text"]
        if not lines:
            return self.restyle(n)
        first = r.choice(lines)
        row = first.parent.nodes[first.parent.nodes.index(first):]
        count = r.choice([1, 2, 3, len(row), len(row) + 1])
        words = self.body()
        packed = op(SCROLL_TEXT, first.number, text(words) + struct.pack("<i", count))
        if not 2 <= count <= len(row) or any(k.kind != "text" for k in row[:count]):
            return packed, False
        for a, b in zip(row, row[1:count]):
            a.set["body"] = b.set["body"]
        row[count - 1].set["body"] = f'"{words}"'
        return packed, True

    def restyle(self, n):
        if n is self.root:
            key = self.r.choice(["background", "size", "radius", "opacity"])
            value = pair(self.r.randint(120, 400), self.r.randint(60, 140)) if key == "size" else self.value(key)
        else:
            key = self.r.choice(self.KEYS[n.kind])
            value = self.value(key)
        n.set[key] = value
        said = [float(v) for v in re.findall(r"-?[\d.]+", value)] if key not in ("body", "visible", "clip") else []
        short = {"background": SET_BACKGROUND, "color": SET_FOREGROUND, "position": SET_POSITION, "size": SET_SIZE, "matrix": SET_TRANSFORM,
                 "body": SET_TEXT, "visible": SET_VISIBILITY}.get(key)
        if short is None or self.r.random() < .3:
            return op(SET_PROPERTY, n.number, text(key) + text(value)), True
        if key in ("background", "color"):
            red, green, blue, alpha = map(int, said)
            return op(short, n.number, struct.pack("<I", red << 24 | green << 16 | blue << 8 | alpha)), True
        if key == "body":
            return op(short, n.number, text(value[1:-1])), True
        if key == "visible":
            return op(short, n.number, struct.pack("<i", value == "true")), True
        return op(short, n.number, struct.pack(f"<{len(said)}d", *said)), True

    def wrong(self, n):
        """Something Swen must refuse, and refuse whole."""
        used = self.r.choice(list(self.ids))
        parent = n if n.kind != "text" else self.root
        return self.r.choice([
            op(SET_TEXT, 99999, text("nobody")),
            op(SET_POSITION, 0, struct.pack("<dd", 0, 0)),
            op(SET_PROPERTY, 0, text("z") + text("5")),
            op(SET_POSITION, n.number, struct.pack("<dd", float("nan"), 1)),
            op(SET_PROPERTY, n.number, text("opacity") + text("2")),
            op(SET_PROPERTY, n.number, text("colour") + text("(1, 2, 3, 4)")),
            # The first node is fine, the second not: neither may stay.
            op(INSERT, parent.number, text(f"rect {{ size (50, 50) background (255, 0, 0, 255) }} rect {{ id {used} size (9, 9) }}") + struct.pack("<i", 0)),
            op(INSERT, parent.number, text("text { body \"no end }") + struct.pack("<i", -1)),
            op(REPLACE, parent.number, text("container { nodes [ rect { size (5, 5) } ")),
        ]), False


# ---- who takes part. Each is a process of its own

def rest(apps, pipe, scenes):
    """Holds still and says what should be on the screen. True if it is over. Clicks have
    changed which app is on top, so it also notes when each is given the keyboard."""
    pipe.send(("scene", scenes))
    given = []
    while True:
        ready = select.select([pipe] + [a.s for a in apps], [], [])[0]
        for a in apps:
            if a.s in ready:
                kind, body = a.read()
                if kind == EVENT and struct.unpack_from("<i", body)[0] == FOCUSED and body[-4:] == b"\1\0\0\0":
                    given.append((time.monotonic(), a.slot))
        if pipe in ready:
            said = pipe.recv()
            if said != "order":
                return said == "end"
            pipe.send(("order", given))


def apps_that_check(world, seed, pipe):
    """Changes random trees, and knows at any time what Swen should show and refuse."""
    os.nice(10)
    r = random.Random(seed)
    counts = {"batches": 0, "ops": 0, "refused": 0, "restarts": 0}

    def start():
        # The order in which apps open is the order in which they lie on each other.
        with world.door:
            a = App(world)
            a.model = Model(r)
            a.send(OPEN, text(a.model.root.markup()))
            a.batch()
            a.shown()
        assert not a.refused, a.refused
        return a

    mine = [start() for _ in range(3)]
    while True:
        while pipe.poll():
            pipe.recv()
            if rest(mine, pipe, [(a.slot, a.model.root.markup()) for a in mine]):
                pipe.send(("counts", counts))
                return
        expected = []
        for i, a in enumerate(mine):
            if r.random() < .02:
                # Gone in the middle of a message, and back as another.
                a.s.sendall(struct.pack("<II", 5000, BATCH) + b"half")
                a.s.close()
                a = mine[i] = start()
                counts["restarts"] += 1
            for _ in range(r.randint(1, 4)):
                ops = [a.model.change() for _ in range(r.choice([1, 2, 5, 20]))]
                a.batch(*(o for o, _ in ops))
                bad = [k for k, (_, good) in enumerate(ops) if not good]
                expected.append((a, a.number, bad, ops))
                counts["batches"] += 1
                counts["ops"] += len(ops)
                counts["refused"] += len(bad)
        for a in mine:
            a.shown()
        for a, number, bad, ops in expected:
            said = a.refused.pop(number, [])
            # Swen names eight, and counts the rest.
            want = [f"op {k} on " for k in bad[:8]] + ([f"and {len(bad) - 8} more"] if len(bad) > 8 else [])
            if len(said) != len(want) or not all(s.startswith(w) for s, w in zip(said, want)):
                raise AssertionError(f"batch {number}: refused {said}, expected {want}; ops {ops}")
        time.sleep(r.choice([0, 0, .002, .02]))


def vandal(world, seed):
    """An app of the worst kind, until it is quiet time. It dies with everything open."""
    # Swen has to cope with what they send, not with a lack of processors.
    os.nice(10)
    r = random.Random(seed)
    markup = 'app { id 0 size (300, 130) background (%d, 20, 20, 255) events (press, move, keys) nodes [ text { id 1 body "vandal" } container { id 2 } ] }'

    def come():
        with world.door:
            return App(world, 5)

    def crash():
        a = come()
        a.send(OPEN, text(markup % r.randrange(256)))
        body = struct.pack("<i", 1) + op(SET_TEXT, 1, text("x" * r.randrange(3000)))
        whole = struct.pack("<II", len(body), BATCH) + body
        a.s.sendall(whole * 3 + whole[:r.randrange(len(whole))])

    def garbage():
        a = come()
        a.send(OPEN, text(markup % 90))
        body = bytearray(struct.pack("<i", 1) + op(SET_TEXT, 1, text("abc")) + op(INSERT, 2, text("rect { size (50, 50) }") + struct.pack("<i", 0))
                         + op(SET_POSITION, 1, struct.pack("<dd", 5, 5)) + op(REPLACE, 2, text("text { id 7 }")))
        for _ in range(r.randint(1, 6)):
            body[r.randrange(len(body))] ^= 1 << r.randrange(8)
        a.send(BATCH, bytes(body))
        a.s.sendall(r.randbytes(r.randrange(200)))
        a.s.shutdown(socket.SHUT_WR)
        while a.s.recv(65536):
            pass

    def flood():
        a = come()
        a.send(OPEN, text(markup % 200))
        end = time.monotonic() + r.uniform(.2, 1)
        while time.monotonic() < end and not world.quiet.is_set():
            a.batch(*(op(SET_POSITION, 1, struct.pack("<dd", r.randrange(300), r.randrange(130))) for _ in range(50)), op(SET_TEXT, 1, text(str(a.number))))
            while select.select([a.s], [], [], 0)[0]:
                a.s.recv(65536)

    def glutton():
        a = come()
        a.send(OPEN, text(markup % 120))
        for i in range(22):
            a.batch(op(INSERT, 2, text('rect { size (9, 9) background (0, 200, 0, 90) } ' * 1000) + struct.pack("<i", -1)))
            if world.quiet.is_set():
                return
        for i in range(8):
            a.batch(op(SET_TEXT, 1, text(chr(65 + i) * 1000000)))
        a.shown()

    def deaf():
        a = come()
        a.send(OPEN, text(markup % 50))
        for i in range(20000):
            a.batch(*(op(REMOVE, 5000 + k) for k in range(20)))
            if world.quiet.is_set():
                return

    while not world.quiet.is_set():
        with contextlib.suppress(OSError):
            r.choice([crash, crash, crash, garbage, garbage, garbage, flood, glutton, deaf])()
    os._exit(0)


METRONOME = 'app { id 0 size (200, 100) background (90, 90, 60, 255) events (keys) nodes [ text { id 1 position (10, 10) color (255, 255, 255, 255) body "%s" } ] }'


def metronome(world, pipe):
    """An app that behaves: a small change at a time, and how long each took to show."""
    with world.door:
        a = App(world, 60)
        a.send(OPEN, text(METRONOME % 0))
        a.batch()
        a.shown()
    pipe.send("ready")
    took = []
    i = 0
    while True:
        while pipe.poll():
            if pipe.recv() == "end" or rest([a], pipe, [(a.slot, METRONOME % i)]):
                pipe.send(took)
                return
        i += 1
        began = time.monotonic()
        a.batch(op(SET_TEXT, 1, text(str(i))))
        a.shown()
        took.append((began, (time.monotonic() - began) * 1e3))
        time.sleep(.008)


class User:
    """Someone with a mouse, a keyboard and no patience, on X11."""
    CONTROL, ALT, ESCAPE, TAB = 0xffe3, 0xffe9, 0xff1b, 0xff09

    def __init__(self, display):
        self.x, self.t = ctypes.CDLL("libX11.so.6"), ctypes.CDLL("libXtst.so.6")
        x = self.x
        x.XOpenDisplay.restype, x.XDefaultRootWindow.restype = ctypes.c_void_p, ctypes.c_ulong
        x.XQueryTree.argtypes = [ctypes.c_void_p, ctypes.c_ulong] + [ctypes.c_void_p] * 4
        x.XGetWindowAttributes.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.c_void_p]
        x.XKeysymToKeycode.argtypes = [ctypes.c_void_p, ctypes.c_ulong]
        self.d = ctypes.c_void_p(x.XOpenDisplay(display.encode()))
        a, b, n, kids = ctypes.c_ulong(), ctypes.c_ulong(), ctypes.c_uint(), ctypes.POINTER(ctypes.c_ulong)()
        x.XQueryTree(self.d, x.XDefaultRootWindow(self.d), ctypes.byref(a), ctypes.byref(b), ctypes.byref(kids), ctypes.byref(n))
        size = (ctypes.c_int * 40)()

        def area(w):
            x.XGetWindowAttributes(self.d, w, size)
            return size[2] * size[3]
        self.w = ctypes.c_ulong(max((kids[i] for i in range(n.value)), key=area))
        x.XSetInputFocus(self.d, self.w, 1, 0)

    def key(self, *syms):
        codes = [self.x.XKeysymToKeycode(self.d, s if isinstance(s, int) else ord(s)) for s in syms]
        for c in codes:
            self.t.XTestFakeKeyEvent(self.d, c, 1, 0)
        for c in reversed(codes):
            self.t.XTestFakeKeyEvent(self.d, c, 0, 0)

    def size(self, w, h):
        self.x.XMoveResizeWindow(self.d, self.w, 0, 0, w, h)

    def calm(self, w, h):
        self.key(self.CONTROL, self.ALT, self.ESCAPE)
        self.t.XTestFakeMotionEvent(self.d, -1, w - 1, h - 1, 0)
        self.size(w, h)
        self.x.XSync(self.d, 0)

    def next_app(self):
        self.key(self.CONTROL, self.ALT, self.TAB)
        self.x.XSync(self.d, 0)

    def act(self, r, w, h):
        what = r.random()
        if what < .6:
            self.t.XTestFakeMotionEvent(self.d, -1, r.randrange(w), r.randrange(h), 0)
        elif what < .8:
            button = r.choice([1, 1, 1, 3, 4, 5])
            self.t.XTestFakeButtonEvent(self.d, button, 1, 0)
            self.t.XTestFakeButtonEvent(self.d, button, 0, 0)
        elif what < .93:
            self.key(r.choice("abcxyz"))
        elif what < .95:
            self.key(self.CONTROL, self.ALT, self.TAB)
        elif what < .96:
            self.key(self.CONTROL, self.ALT, "r")
        else:
            self.size(r.randint(680, w), r.randint(450, h))
        self.x.XSync(self.d, 0)


def user(world, seed):
    os.dup2(os.open(os.devnull, os.O_WRONLY), 2)  # Xlib complains if Swen dies
    someone, r = User(world.display), random.Random(seed)
    while not world.quiet.is_set():
        someone.act(r, world.w, world.h)
        time.sleep(r.choice([0, .001, .01]))
    someone.calm(world.w, world.h)


# ---- a Swen and its display

class World:
    def __init__(self, name, tmp, env, w, h, scale=1, display=None, copied=False):
        self.name, self.tmp, self.env, self.w, self.h, self.scale, self.display = name, tmp, env, w, h, scale, display
        self.door, self.quiet, self.arrivals = multiprocessing.Lock(), multiprocessing.Event(), multiprocessing.Value("q", 0, lock=False)
        size = "$screen_width, $screen_height" if display else f"{w}, {h}"
        desk = Path(tmp, "desk.swen")
        desk.write_text(DESK % ("", size))
        self.log = open(tmp + "/log", "w+")
        hide = ["unshare", "-Urm", "sh", "-c", 'mount --bind /dev/null /dev/udmabuf && exec "$@"', "sh"] if copied else []
        self.p = subprocess.Popen([*hide, SWEN, "run", desk, "--size", f"{w}x{h}"], env=env, stdout=subprocess.DEVNULL, stderr=self.log)
        end = time.monotonic() + 10
        while not (found := re.search(r"apps connect at (\S+)", Path(tmp, "log").read_text())):
            assert self.p.poll() is None and time.monotonic() < end, "Swen did not start"
            time.sleep(.02)
        self.path = found[1]
        time.sleep(.6)

    def alive(self):
        assert self.p.poll() is None, f"Swen died with {self.p.returncode}: {Path(self.tmp, 'log').read_text()[-2000:]}"

    def grab(self):
        if self.display:
            picture = ImageGrab.grab(xdisplay=self.display)
        else:
            file = self.tmp + "/grab.ppm"
            subprocess.run(["grim", "-t", "ppm", file], env=self.env, check=True)
            picture = Image.open(file)
        return picture.crop((0, 0, self.w * self.scale, self.h * self.scale)).convert("RGB")

    def order(self, resting, count):
        """The apps from the lowest up: each turn of control+alt+tab takes the lowest to the top."""
        someone = User(self.display)
        someone.calm(self.w, self.h)
        time.sleep(.2)
        for p in resting:  # what the user did before
            p.pipe.send("order")
        before = {tuple(x) for p in resting for x in hear(p)[1]}
        for _ in range(count):
            someone.next_app()
            time.sleep(.06)
        time.sleep(.1)
        for p in resting:
            p.pipe.send("order")
        given = sorted({tuple(x) for p in resting for x in hear(p)[1]} - before)
        someone.calm(self.w, self.h)
        slots = [slot for _, slot in given]
        assert len(slots) == len(set(slots)) == count, f"{count} apps, but the keyboard went to {slots}"
        return slots

    def expect(self, scenes, label, order=None):
        """The screen shows what a Swen would that starts with these apps. Else the box that differs."""
        apps = []
        for slot, markup in sorted(scenes, key=lambda s: order.index(s[0]) if order else s[0]):
            at = 40 + slot % 8 * 32
            apps.append(markup.replace("app { id 0 ", f"app {{ id 0 position ({at}, {at}) ", 1))
        file, wanted = self.tmp + "/want.swen", self.tmp + "/want.png"
        Path(file).write_text(DESK % (" ".join(apps), f"{self.w}, {self.h}"))
        subprocess.run([SWEN, "shot", file, wanted, "--size", f"{self.w}x{self.h}", "--scale", str(self.scale)], check=True, capture_output=True, timeout=30)
        want = Image.open(wanted).convert("RGB")
        end = time.monotonic() + 4
        while True:
            got = self.grab()
            apart = ImageChops.difference(got, want).point(lambda v: 255 if v > SHADES else 0)
            box = apart.getbbox()
            if box is None:
                return None
            if time.monotonic() > end:
                keep = ROOT / "bin/storm"
                keep.mkdir(exist_ok=True)
                name = f"{self.name}-{label}".replace(" ", "-")
                got.save(keep / (name + "-got.png"))
                want.save(keep / (name + "-want.png"))
                (keep / (name + ".swen")).write_text(Path(file).read_text())
                count = sum(1 for v in apart.convert("L").tobytes() if v)
                return f"{count} pixels in {box}, see bin/storm/{name}-*"
            time.sleep(.1)

    def memory(self):
        for line in open(f"/proc/{self.p.pid}/smaps_rollup"):
            if line.startswith("Anonymous:"):
                return int(line.split()[1])

    def files(self):
        out = []
        for fd in os.listdir(f"/proc/{self.p.pid}/fd"):
            with contextlib.suppress(OSError):
                out.append(re.sub(r"\d{3,}", "N", os.readlink(f"/proc/{self.p.pid}/fd/{fd}")))
        return sorted(out)

    def probe(self):
        """What the same small app costs now: KB, open files, thousand instructions a change, ms of CPU a second when idle."""
        with self.door:
            a = App(self)
            a.send(OPEN, text(METRONOME % "probe"))
            a.batch()
            a.shown()
        time.sleep(.3)

        def change(i):
            a.batch(op(SET_TEXT, 1, text(f"probe {i}")))
            a.shown()
        for i in range(20):
            change(i)
        with counter(self.p.pid) as count:
            for i in range(60):
                change(i)
            work = count() / 60
        time.sleep(.2)
        before = time.clock_gettime((~self.p.pid << 3) | 2)
        time.sleep(1)
        idle = (time.clock_gettime((~self.p.pid << 3) | 2) - before) * 1e3
        out = self.memory(), self.files(), work / 1e3, idle
        a.s.close()
        time.sleep(.3)
        return out


@contextlib.contextmanager
def counter(pid):
    """Instructions of a program outside the kernel: they do not depend on who else is busy."""
    attr = bytearray(128)
    struct.pack_into("<IIQ", attr, 0, 0, 128, 1)
    struct.pack_into("<Q", attr, 40, 1 << 5 | 1 << 6)
    fd = ctypes.CDLL(None, use_errno=True).syscall(298, (ctypes.c_char * 128).from_buffer(attr), pid, -1, -1, 0)
    assert fd >= 0, "cannot count instructions: " + os.strerror(ctypes.get_errno())
    try:
        yield lambda: struct.unpack("<Q", os.read(fd, 8))[0]
    finally:
        os.close(fd)


@contextlib.contextmanager
def world(name, scale=None, copied=False):
    with tempfile.TemporaryDirectory(prefix="swen-storm-") as tmp, contextlib.ExitStack() as stack:
        if scale:
            env, _ = stack.enter_context(terminal.wayland(tmp, "/dev/dri/renderD128", scale))
            w = World(name, tmp, env, 720, 408, scale, copied=copied)
        else:
            r, out = os.pipe()
            server = subprocess.Popen(["Xvfb", f":{100 + os.getpid() % 20000}", "-displayfd", str(out), "-screen", "0", "800x600x24", "-nolisten", "tcp", "-noreset"],
                                      pass_fds=[out], stderr=subprocess.DEVNULL)
            stack.callback(server.wait)
            stack.callback(server.terminate)
            os.close(out)
            display = ":" + os.read(r, 16).decode().strip()
            env = dict(os.environ, DISPLAY=display, XDG_RUNTIME_DIR=tmp, SDL_VIDEODRIVER="x11", SDL_FRAMEBUFFER_ACCELERATION="0")
            for k in ("WAYLAND_DISPLAY", "SWEN_SOCKET"):
                env.pop(k, None)
            w = World(name, tmp, env, 800, 600, display=display)
        try:
            yield w
        finally:
            if w.p.poll() is None:
                w.p.terminate()
                try:
                    w.p.wait(5)
                except subprocess.TimeoutExpired:
                    w.p.kill()
                    w.p.wait()


def guarded(pipe, f, *args):
    signal.signal(signal.SIGINT, signal.SIG_IGN)
    try:
        f(*args)
    except BaseException:
        with contextlib.suppress(OSError):
            pipe.send(("broken", traceback.format_exc()))


def begin(f, *args, piped=True):
    ours, theirs = multiprocessing.Pipe()
    p = multiprocessing.Process(target=guarded, args=(theirs, f, *args, *([theirs] if piped else [])), daemon=True)
    p.start()
    theirs.close()
    p.pipe = ours
    return p


def hear(p, patience=60):
    if not p.pipe.poll(patience):
        raise AssertionError("an app got no answer for a minute")
    try:
        said = p.pipe.recv()
    except EOFError:
        raise AssertionError("an app's process ended without a word")
    if isinstance(said, tuple) and said[0] == "broken":
        raise AssertionError("an app that behaves was let down: " + said[1])
    return said


# ---- the storm

def storm(name, scale, seed, seconds, out):
    """One desktop's storm. Reports claims as (claim, holds, what was found)."""
    claims, facts = [], []

    def claim(what, holds, found):
        claims.append((f"{name}: {what}", bool(holds), found))
    try:
        with world(name, scale, copied=scale == 2) as w:
            fresh = w.probe()
            r = random.Random(seed)
            checkers = [begin(apps_that_check, w, r.random()) for _ in range(2)]
            beat = begin(metronome, w)
            hear(beat)
            end = time.monotonic() + seconds
            held, wrong, turn, crowd = [], [], 0, []
            while True:
                w.quiet.clear()
                rabble = [begin(vandal, w, r.random(), piped=False) for _ in range(2)]
                if w.display:
                    rabble.append(begin(user, w, r.random(), piped=False))
                time.sleep(min(4, max(1, end - time.monotonic())))
                w.quiet.set()
                for v in rabble:
                    v.join(20)
                    assert not v.is_alive(), "a vandal hangs"
                w.alive()
                for p in checkers + [beat]:
                    p.pipe.send("scene")
                scenes = [s for p in checkers + [beat] for s in hear(p)[1]]
                turn += 1
                order = w.order(checkers + [beat], len(scenes)) if w.display else None
                if differs := w.expect(scenes, f"seed {seed} check {turn}", order):
                    wrong.append(f"check {turn}: {differs}")
                held.append(w.memory())
                crowd.append(w.arrivals.value)
                last = time.monotonic() >= end
                for p in checkers + [beat]:
                    p.pipe.send("end" if last else "go")
                if last:
                    break
            counts = [hear(p)[1] for p in checkers]
            took = sorted(t for _, t in hear(beat))
            for p in checkers + [beat]:
                p.join(10)
            time.sleep(.5)
            total = {k: sum(c[k] for c in counts) for k in counts[0]}
            facts.append(f"{name}: seed {seed}, {crowd[-1]} connections, {total['batches']} checked batches, {total['ops']} ops of which {total['refused']} wrong, "
                         f"{total['restarts']} restarts, {turn} checks. A change beside it: {took[len(took) // 2]:.0f} ms, {took[len(took) * 99 // 100]:.0f} at p99, {took[-1]:.0f} at worst (machine shared by three storms)")
            claim("the picture is that of a fresh start", not wrong, "; ".join(wrong) or f"{turn} of {turn} the same")
            claim("wrong ops are refused, whole, and no others", True, f"{total['refused']} of {total['ops']}")
            left = w.expect([], f"seed {seed} empty")
            claim("nothing is left on the screen", left is None, left or "empty")
            after = w.probe()
            claim("memory is given back", after[0] <= fresh[0] + CACHES_KB, f"{fresh[0]} KB fresh, {after[0]} after, with caches")
            warm = held[WARM:]
            half = len(warm) // 2
            if half >= 3:
                claim("memory does not grow with time", min(warm[half:]) <= min(warm[:half]) + GROWTH_KB, f"at each check {held} KB")
            pages, others = [[f for f in x[1] if ("memfd:swen" in f) == page] for page in (True, False) for x in [after]], [f for f in fresh[1] if "memfd:swen" not in f]
            claim("no file stays open", len(pages[0]) <= PAGES and len(pages[1]) <= len(others), f"{len(others)} fresh, {len(pages[1])} after, and {len(pages[0])} pages")
            claim("a change costs what it did", after[2] <= fresh[2] * SLOWER, f"{fresh[2]:.0f}k instructions fresh, {after[2]:.0f}k after")
            claim("idle, it sleeps", after[3] < 1, f"{after[3]:.2f} ms of CPU in a second")
            w.p.terminate()
            claim("it ends when asked", w.p.wait(5) == 0, f"exit {w.p.returncode}")
    except BaseException as e:
        claim("it survives", False, f"seed {seed}: " + (str(e) or traceback.format_exc()))
    out.send((claims, facts))


# ---- the full house

def full_house(claims, facts):
    HOUSES, NODES, TEXT = 16, 12400, 4180000

    with world("full house", 2) as w:
        def beating():
            p = begin(metronome, w)
            assert hear(p) == "ready"
            return p

        spans = []

        @contextlib.contextmanager
        def phase(what):
            start = time.monotonic()
            yield
            spans.append((what, start, time.monotonic()))
            w.alive()

        def settle(beat):
            """Judges the spans so far by the beats that began in them or reached into them."""
            beat.pipe.send("end")
            took = hear(beat)
            for what, start, stop in spans:
                those = sorted(ms for t, ms in took if t < stop and t + ms / 1e3 > start)
                if not those:
                    claims.append((f"full house: {what}", False, "not one change was shown"))
                    continue
                usual, worst = those[len(those) // 2], those[-1]
                claims.append((f"full house: {what}", usual <= USUAL_MS and worst <= FREEZE_MS,
                               f"a change beside it takes {usual:.0f} ms, {worst:.0f} at worst, of {len(those)}"))
            spans.clear()

        fresh = w.probe()
        beat = beating()
        with phase("an empty desktop"):
            time.sleep(1.5)

        # Long lists, of which a dozen rows show at a time: row, label, row, label.
        rows, long_ = NODES // 2, "x" * (TEXT // (NODES // 2) - 8)
        some = 1000

        def listing(first, count):
            return " ".join(f'rect {{ position (0, {i * 20}) size (300, 19) background (60, {i % 200}, 90, 255) }} '
                            f'text {{ id {i + 10} position (4, {i * 20}) text_size 12 body "{i:07d} {long_}" }}' for i in range(first, first + count))
        houses = []
        with phase("sixteen neighbours load 200,000 nodes and 64 MB of text"):
            for h in range(HOUSES):
                with w.door:
                    a = App(w, 60)
                    a.send(OPEN, text(f"app {{ id 0 size (300, 130) background ({h * 15}, 40, 40, 255) nodes [ container {{ id 1 }} ] }}"))
                houses.append(a)
            for first in range(0, rows, some):
                for a in houses:
                    a.batch(op(INSERT, 1, text(listing(first, min(some, rows - first))) + struct.pack("<i", -1)))
            for a in houses:
                a.shown()
                assert not a.refused, str(a.refused)[:300]
        settle(beat)
        facts.append(f"full house: loaded in {time.monotonic() - spans[0][1] if spans else 0:.1f} s" if spans else f"full house: {w.memory() // 1024} MiB with {HOUSES * NODES} nodes and {HOUSES * TEXT >> 20} MiB of text")

        # On top now, where each change has to be drawn.
        beat = beating()
        with phase("full, and everyone asleep"):
            time.sleep(1.5)

        def for_seconds(seconds, f):
            end, i = time.monotonic() + seconds, 0
            while time.monotonic() < end:
                f(i)
                i += 1
            return i
        one = houses[-1]

        def scroll(i, those):
            for a in those:
                a.batch(op(SET_POSITION, 1, struct.pack("<dd", 0, -(i % 2000) * 7)))
            for a in those:
                a.shown()
        with phase("one neighbour scrolls its 12,400 nodes"):
            for_seconds(2, lambda i: scroll(i, [one]))
        with phase("all sixteen scroll at once"):
            for_seconds(2.5, lambda i: scroll(i, houses))

        def rewrite(i):
            one.batch(*(op(SET_TEXT, 10 + (i * 1400 + k) % rows, text(f"{i:07d} {long_}")) for k in range(1400)))
            one.shown()
        with phase("one neighbour rewrites its 4 MB of text over and over"):
            times = for_seconds(4, rewrite)
        facts.append(f"full house: {times * 1400 * len(long_) >> 20} MiB of text rewritten in 4 s")

        fresh_rows = [text(" ".join(f"rect {{ id {i + 10000} position (0, {i * 20}) size (300, 19) background ({c}, {i % 200}, 90, 255) }}" for i in range(10000))) for c in (30, 200)]
        with phase("one neighbour replaces 10,000 nodes over and over"):
            def replace(i):
                one.batch(op(REPLACE, 1, fresh_rows[i % 2]))
                one.shown()
            for_seconds(2, replace)
        assert not any(a.refused for a in houses), str([a.refused for a in houses if a.refused])[:500]

        with phase("all sixteen die at once"):
            for a in houses:
                a.s.close()
            time.sleep(1.5)

        small = []
        for i in range(230):
            with w.door:
                a = App(w, 60)
                a.send(OPEN, text(f"app {{ id 0 size ({100 + i}, {130 - i // 4}) background ({i}, 90, 40, 255) nodes [ text {{ id 1 }} rect {{ id 2 size (9, 9) background (255, 255, 255, 255) }} ] }}"))
            small.append(a)

        def dance(i):
            for k, a in enumerate(small):
                a.batch(op(SET_POSITION, 2, struct.pack("<dd", (i * 3 + k) % 90, 20)), op(SET_TEXT, 1, text(f"{k} {i}")))
            for a in small:
                a.shown()
        dance(0)
        with phase("230 small apps change on every frame"):
            for_seconds(2.5, dance)
        for a in small:
            a.s.close()
        settle(beat)
        beat.join(10)
        time.sleep(1)
        after = w.probe()
        claims.append(("full house: memory is given back", after[0] <= fresh[0] + LEFTOVER_KB, f"{fresh[0]} KB fresh, {after[0]} after"))
        claims.append(("full house: a change costs what it did", after[2] <= fresh[2] * SLOWER, f"{fresh[2]:.0f}k instructions fresh, {after[2]:.0f}k after"))
        left = w.expect([], "empty")
        claims.append(("full house: nothing is left on the screen", left is None, left or "empty"))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--seconds", type=float, default=20, help="how long the storm lasts (default: 20)")
    parser.add_argument("--seed", type=int, default=random.randrange(10**6))
    parser.add_argument("--swen", help="another build of Swen")
    parser.add_argument("--only", choices=["storm", "house"])
    args = parser.parse_args()
    if args.swen:
        global SWEN
        SWEN = os.path.abspath(args.swen)
    claims, facts = [], []
    if args.only != "house":
        running = []
        for i, (name, scale) in enumerate([("X11", None), ("Wayland", 1), ("Wayland, scale 2", 2)]):
            ours, theirs = multiprocessing.Pipe()
            # Not a daemon: it has children of its own.
            p = multiprocessing.Process(target=storm, args=(name, scale, args.seed + i, args.seconds, theirs))
            p.start()
            theirs.close()
            running.append((name, p, ours))
        for name, p, ours in running:
            try:
                got = ours.recv()
            except EOFError:
                got = [(f"{name}: it survives", False, "the storm itself ended")], []
            p.join()
            claims += got[0]
            facts += got[1]
    if args.only != "storm":
        # Alone, as this one is about time.
        try:
            full_house(claims, facts)
        except BaseException as e:
            claims.append(("full house: it survives", False, str(e) or traceback.format_exc()))
    print("\n".join(facts))
    for what, holds, found in claims:
        print(f"{'holds ' if holds else 'BROKEN'}  {what}: {found}")
    broken = sum(not holds for _, holds, _ in claims)
    print(f"{len(claims) - broken} of {len(claims)} claims hold")
    return broken > 0


if __name__ == "__main__":
    multiprocessing.set_start_method("fork")
    sys.exit(main())
