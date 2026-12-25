#!/usr/bin/env python3
"""Run the same PTY writer under Swen + libghostty-vt and stock Ghostty."""
import argparse
import contextlib
import os
import re
import shutil
from pathlib import Path
import socket
import statistics
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
HERE = str(Path(__file__).resolve())
# The final line starts with a six-cell marker, sampled from the X server.
BOX = (0, 23 * 17, 54, 17)
LAST = b"\033[24;1H"
WORDS = (b"iiiiii", b"MMMMMM")
FLOOD = 200000
# What the writer is asked for on Wayland, and by how many lines it scrolls.
CASES = {"word": (b"w", 0), "scroll": (b"s", 1), "scroll3": (b"3", 3), "scroll8": (b"8", 8), "page": (b"p", 0), "flood": (b"f", 0)}
BARE = "Ghostty without scrollback"


def line(i):
    return WORDS[i % 2] + (b"   /home/user/dev/zig/swen   " + bytes([65+i % 26])*40)


def page(i):
    return b"".join(b"\033[%d;1H" % (y+1) + line(i+23-y) for y in range(24))


def write_all(data):
    data = memoryview(data)
    while data:
        data = data[os.write(1, data[:65536]):]


def writer(path):
    # This process runs inside the terminal, outside its measured CPU budget.
    import tty
    tty.setraw(0)
    flood = b"".join(b"%07d the quick brown fox jumps over the lazy dog\r\n" % n for n in range(FLOOD))
    with socket.socket(socket.AF_UNIX) as s:
        s.connect(path)
        w, h = os.get_terminal_size()
        s.sendall(bytes([w, h]))
        i = 0
        while cmd := s.recv(1):
            if cmd == b"r":
                i = 0
                data = b"\033[?25l\033[2J" + page(i)
            elif cmd == b"c":
                data = b"\033[2J"
            elif cmd == b"e":
                data = LAST + b"edited"
            elif cmd == b"v":
                # Reconstruct the expected viewport independently of VT scrolling.
                ids = list(range(23, -1, -1)) + list(range(1, i+1))
                data = b"\r\n".join(line(j) for j in ids[-24:])
                data = b"\033[H" + data
            elif cmd == b"f":
                write_all(flood)
                s.sendall(b"d")
                continue
            elif cmd.isdigit():
                n = int(cmd)
                data = LAST + b"".join(b"\r\n" + line(i+k) for k in range(1, n+1))
                i += n
            else:
                i += 1
                data = {b"w": lambda: LAST + WORDS[i % 2],
                        b"s": lambda: LAST + b"\r\n" + line(i),
                        b"p": lambda: page(i)}[cmd]()
            write_all(data)


if __name__ == "__main__" and sys.argv[1:2] == ["--writer"]:
    writer(sys.argv[2])
    sys.exit(0)

from launcher import Screen, cpu, memory


@contextlib.contextmanager
def process(args, env, **kwargs):
    p = subprocess.Popen(args, env=env, cwd=ROOT, **kwargs)
    try:
        yield p
    finally:
        if p.poll() is None:
            p.terminate()
            try:
                p.wait(3)
            except subprocess.TimeoutExpired:
                p.kill()
                p.wait()


@contextlib.contextmanager
def display(tmp):
    r, w = os.pipe()
    with process(["Xvfb", f":{100 + os.getpid() % 20000}", "-displayfd", str(w),
                  "-screen", "0", "720x408x24", "-nolisten", "tcp", "-noreset"],
                 os.environ, pass_fds=[w]) as server:
        os.close(w)
        number = os.read(r, 16).decode().strip()
        os.close(r)
        if not number:
            raise RuntimeError("Xvfb failed")
        env = dict(os.environ, DISPLAY=":" + number, XDG_RUNTIME_DIR=tmp,
                   GDK_BACKEND="x11", SDL_VIDEODRIVER="x11", SDL_FRAMEBUFFER_ACCELERATION="0",
                   LIBGL_ALWAYS_SOFTWARE="1", GTK_A11Y="none", DBUS_SESSION_BUS_ADDRESS="unix:path="+tmp+"/no-bus")
        for k in ("WAYLAND_DISPLAY", "SWEN_SOCKET", "FONTCONFIG_FILE"):
            env.pop(k, None)
        yield env, server.pid


@contextlib.contextmanager
def session(name, env, tmp, verbose, swen="bin/swen", stats=None):
    path = tmp + "/writer"
    with contextlib.ExitStack() as stack:
        listener = stack.enter_context(socket.socket(socket.AF_UNIX))
        listener.bind(path)
        stack.callback(os.unlink, path)
        listener.listen()
        listener.settimeout(15)
        child = [sys.executable, HERE, "--writer", path]
        pids = []
        if not name.startswith("Ghostty"):
            options = ["--no-scroll-copy"] if name == "Repaint" else []
            if verbose:
                options.append("--stats")
            desktop = stack.enter_context(process(
                [swen, "run", "terminal/desktop.swen", *options],
                dict(env, FONTCONFIG_FILE=str(ROOT / "terminal/fonts.conf")),
                stdout=stats, stderr=subprocess.PIPE))
            pids.append(desktop.pid)
            line = desktop.stderr.readline()
            if b"apps connect at" not in line:
                raise RuntimeError(line)
            env = env.copy()
            env.pop("SWEN_TERMINAL_SET_TEXT", None)
            if name in ("SetText", "Repaint"):
                env["SWEN_TERMINAL_SET_TEXT"] = "1"
            args = ["bin/swen-terminal"]
        else:
            args = ["ghostty", "--config-default-files=false", "--gtk-single-instance=false",
                    "--window-decoration=false", "--window-width=80", "--window-height=24",
                    "--font-family=Liberation Mono", "--font-size=11.25", "--foreground=ffffff",
                    "--background=282c34", "--window-padding-x=0", "--window-padding-y=0",
                    "--scrollbar=never", "--shell-integration=none", "-e"]
            if name == BARE:
                args.insert(1, "--scrollback-limit=0")
        term = stack.enter_context(process(args + child, env, stderr=None if verbose or not name.startswith("Ghostty") else subprocess.DEVNULL))
        pids.append(term.pid)
        conn = stack.enter_context(listener.accept()[0])
        conn.settimeout(5)
        size = conn.recv(2, socket.MSG_WAITALL)
        if size != bytes([80, 24]):
            raise RuntimeError(f"{name}: expected 80x24, got {list(size)}")
        try:
            yield conn, pids
        finally:
            conn.close()
            try:
                term.wait(3)
            except subprocess.TimeoutExpired:
                pass


def trial(name, args):
    with tempfile.TemporaryDirectory(prefix="swen-vt-") as tmp, display(tmp) as (env, server):
        screen = Screen(env["DISPLAY"])
        with session(name, env, tmp, args.verbose) as (conn, pids):
            conn.sendall(b"r")
            time.sleep(1)
            if args.verbose:
                from PIL import ImageGrab
                ImageGrab.grab(xdisplay=env["DISPLAY"]).save(ROOT / "bin" / (name + ".png"))
            marker = [screen.look(BOX)]
            conn.sendall(b"w")
            if screen.until(lambda b: b != marker[0], BOX) is None:
                raise RuntimeError(f"{name}: no visible update on line 24")
            time.sleep(.2)
            marker.append(screen.look(BOX))

            def show(cmd, index, pause=0):
                start = time.monotonic()
                conn.sendall(cmd)
                if pause:
                    time.sleep(pause)
                if screen.until(lambda b: b == marker[index % 2], BOX, 2) is None:
                    raise RuntimeError(f"{name}: {cmd} frame {index} missed")
                return (time.monotonic()-start)*1000

            results = {}
            for cmd, label in [(b"w", "word"), (b"s", "scroll"), (b"p", "page")]:
                show(b"r", 0, .1)
                # Warm up each workload. End with marker 0.
                for i in range(1, 5):
                    show(cmd, i, .05)
                latency = []
                for i in range(1, args.frames+1):
                    time.sleep(.035)
                    latency.append(show(cmd, i))
                # Separate CPU pass: one tiny X read per update if ready.
                show(b"r", 0, .1)
                before, x_before = cpu(pids), cpu([server])
                for i in range(1, args.frames+1):
                    show(cmd, i, .05)
                elapsed = (cpu(pids)-before)*1000/args.frames
                x = (cpu([server])-x_before)*1000/args.frames
                results[label] = [elapsed, x, statistics.median(latency)]
                print(f"{name:7} {label:7} CPU {elapsed:.3f} + X {x:.3f} ms, visible {results[label][2]:.2f} ms", flush=True)
            results["MiB"] = [memory(pids)]
            print(f"{name} private {results['MiB'][0]:.1f} MiB", flush=True)
            return results


@contextlib.contextmanager
def wayland(tmp, device, scale=1):
    # No physical outputs, input devices, user configuration or shared desktop.
    config = Path(tmp, "sway.conf")
    config.write_text(f"swaybg_command -\noutput * mode {720*scale}x{408*scale}\noutput * scale {scale}\ndefault_border none\nxwayland disable\n")
    env = dict(os.environ, XDG_RUNTIME_DIR=tmp, GDK_BACKEND="wayland", SDL_VIDEODRIVER="wayland",
               GTK_A11Y="none", DBUS_SESSION_BUS_ADDRESS="unix:path="+tmp+"/no-bus")
    for k in ("WAYLAND_DISPLAY", "WAYLAND_SOCKET", "DISPLAY", "SWEN_SOCKET", "SWAYSOCK",
              "FONTCONFIG_FILE", "LIBGL_ALWAYS_SOFTWARE"):
        env.pop(k, None)
    headless = dict(env, WLR_SCENE_DISABLE_DIRECT_SCANOUT="1", WLR_BACKENDS="headless", WLR_RENDERER="gles2", WLR_RENDER_DRM_DEVICE=device)
    local = ROOT / "bin/wayland-deps/usr"
    sway = "sway"
    if (local / "bin/sway").is_file():
        sway = str(local / "bin/sway")
        headless["LD_LIBRARY_PATH"] = str(local / "lib")
    with process([sway, "-c", config], headless) as server:
        for _ in range(200):
            sockets = [p for p in Path(tmp).glob("wayland-*") if p.is_socket()]
            if sockets:
                break
            if server.poll() is not None:
                raise RuntimeError("headless sway failed")
            time.sleep(.025)
        else:
            raise TimeoutError("no private Wayland socket")
        env["WAYLAND_DISPLAY"] = sockets[0].name
        time.sleep(.2)
        yield env, server.pid


def render_ns(pids):
    """Linux DRM busy time. Count duplicated descriptors of a client only once."""
    clients = {}
    for pid in pids:
        for fd in Path(f"/proc/{pid}/fdinfo").iterdir():
            try:
                fields = dict(s.split(":", 1) for s in fd.read_text().splitlines() if ":" in s)
            except FileNotFoundError:
                continue
            if "drm-engine-render" in fields:
                clients[fields["drm-client-id"]] = int(fields["drm-engine-render"].split()[0])
    return sum(clients.values())


def flood_trial(conn, pids, server):
    """CPU and GPU of the whole flood, and how long the terminal took to accept it."""
    conn.settimeout(60)
    conn.sendall(b"r")
    time.sleep(.3)
    gpu, compositor = render_ns(pids), render_ns([server])
    before, base, start = cpu(pids), cpu([server]), time.monotonic()
    conn.sendall(b"f")
    if conn.recv(1) != b"d":
        raise RuntimeError("the flood did not end")
    took = (time.monotonic()-start)*1000
    time.sleep(.2)
    elapsed, wl = (cpu(pids)-before)*1000, (cpu([server])-base)*1000
    gpu, compositor = (render_ns(pids)-gpu)/1e6, (render_ns([server])-compositor)/1e6
    return [elapsed, wl, gpu, compositor, elapsed+wl, gpu+compositor, took]


def wayland_trial(name, args):
    from PIL import Image
    from io import BytesIO
    wide, high, cell = 720*args.scale, 408*args.scale, 17*args.scale
    with tempfile.TemporaryDirectory(prefix="swen-vt-") as tmp, wayland(tmp, args.device, args.scale) as (env, server):
        swen = args.layout_compare if name == "Before" else "bin/swen"
        with session(name, env, tmp, args.verbose, swen) as (conn, pids):
            def snapshot(raw=False):
                # Outside the measured interval: screencopy itself costs GPU time.
                time.sleep(.2)
                data = subprocess.check_output(["grim", "-t", "ppm", "-"], env=env)
                image = Image.open(BytesIO(data))
                if image.size != (wide, high):
                    raise RuntimeError(f"unexpected output size {image.size}")
                if raw:
                    return image.tobytes()
                ink = image.convert("L").point(lambda v: 255 if v >= 128 else 0, mode="1")
                return [ink.crop((0, y*cell, wide, (y+1)*cell)).tobytes() for y in range(24)]

            conn.sendall(b"r")
            time.sleep(1)
            initial = snapshot()
            if args.verbose:
                Image.open(BytesIO(subprocess.check_output(["grim", "-t", "ppm", "-"], env=env))).save(ROOT / "bin" / (name+"-wl.png"))
            if len(set(initial)) != 24:
                raise RuntimeError(f"{name}: missing rows")
            results = {}
            for label in args.cases:
                if label == "flood":
                    continue
                cmd, lines = CASES[label]
                conn.sendall(b"r")
                time.sleep(.1)
                conn.sendall(cmd)
                changed = snapshot()
                if changed[-1] == initial[-1]:
                    raise RuntimeError(f"{name}: no visible {label}")
                if lines and changed[:-lines] != initial[lines:]:
                    raise RuntimeError(f"{name}: incorrect scroll")
                if cmd == b"w" and changed[:-1] != initial[:-1]:
                    raise RuntimeError(f"{name}: extra changes")
                if cmd == b"p" and changed[1:] != initial[:-1]:
                    raise RuntimeError(f"{name}: incorrect page")
                for _ in range(4):
                    conn.sendall(cmd)
                    time.sleep(.05)
                gpu, compositor = render_ns(pids), render_ns([server])
                before, base = cpu(pids), cpu([server])
                for _ in range(args.frames):
                    conn.sendall(cmd)
                    time.sleep(.05)
                elapsed = (cpu(pids)-before)*1000/args.frames
                wl = (cpu([server])-base)*1000/args.frames
                gpu = (render_ns(pids)-gpu)/1e6/args.frames
                compositor = (render_ns([server])-compositor)/1e6/args.frames
                if compositor <= 0 or (name == "Ghostty" and gpu <= 0):
                    raise RuntimeError("no GPU render time recorded, check DRM fdinfo support")
                if cmd == b"s":
                    scrolled = snapshot(raw=True)
                    # A partial edit must still address the visible rows when
                    # the current shm buffer starts partway into its pool.
                    conn.sendall(b"e")
                    edited = snapshot(raw=True)
                    last = 23 * cell * wide * 3
                    if edited[:last] != scrolled[:last] or edited == scrolled:
                        raise RuntimeError(f"{name}: incorrect edit after scroll")
                    conn.sendall(b"c")
                    if snapshot(raw=True) == edited:
                        raise RuntimeError(f"{name}: failed to clear viewport")
                    conn.sendall(b"v")
                    if snapshot(raw=True) != scrolled:
                        raise RuntimeError(f"{name}: scroll differs from fresh repaint")
                results[label] = [elapsed, wl, gpu, compositor, elapsed+wl, gpu+compositor]
                print(f"{name:7} {label:7} CPU {elapsed:.3f} + {wl:.3f}, GPU {gpu:.3f} + {compositor:.3f} ms", flush=True)
            # Before the flood, which leaves Ghostty with its scrollback.
            results["MiB"] = [memory(pids)]
            if "flood" in args.cases:
                results["flood"] = flood_trial(conn, pids, server)
                print(f"{name:7} flood   CPU {results['flood'][0]:.1f} ms, accepted in {results['flood'][-1]:.0f} ms", flush=True)
            return results


def footprint(pid):
    """Private memory, PSS and GPU memory in MiB, and threads."""
    fields = dict(line.split(":", 1) for line in open(f"/proc/{pid}/smaps_rollup") if line.endswith("kB\n"))
    clients = {}
    units = {"": 1 / 1048576, "KiB": 1 / 1024, "MiB": 1}
    for fd in Path(f"/proc/{pid}/fdinfo").iterdir():
        try:
            text = fd.read_text()
        except FileNotFoundError:
            continue
        # A client may have several descriptors, which say the same.
        if client := re.search(r"drm-client-id:\s*(\d+)", text):
            sizes = re.findall(r"drm-resident-\S+:\s*(\d+) ?(KiB|MiB)?", text)
            clients[client[1]] = sum(int(n) * units[unit] for n, unit in sizes)
    return [memory([pid]), int(fields["Pss"].split()[0]) / 1024, sum(clients.values()),
            len(os.listdir(f"/proc/{pid}/task"))]


def footprint_trial(name, args):
    """What a terminal holds at four moments. One runs at a time: two would share pages."""
    results = {}
    with tempfile.TemporaryDirectory(prefix="swen-vt-") as tmp, wayland(tmp, args.device, args.scale) as (env, _):
        with session(name, env, tmp, args.verbose) as (conn, pids):
            def note(when):
                results[when] = [sum(v) for v in zip(*map(footprint, pids))]
            conn.settimeout(60)
            time.sleep(1)
            note("idle")
            conn.sendall(b"r")
            for i in range(20):
                time.sleep(.05)
                conn.sendall((b"p", b"3", b"s")[i % 3])
            time.sleep(.2)
            note("used")
            conn.sendall(b"f")
            if conn.recv(1) != b"d":
                raise RuntimeError("the flood did not end")
            time.sleep(.2)
            note("flood")
            time.sleep(1)
            note("settled")
    return results


def libraries(*programs):
    """The files that the linker loads. What a program opens later is not among them."""
    found = set()
    for program in programs:
        listed = subprocess.check_output(["ldd", program], text=True)
        found.update(Path(p).resolve() for p in re.findall(r"(/\S+) \(0x", listed))
    return found


def print_sizes():
    def size(paths):
        return sum(p.stat().st_size for p in paths) / 1048576
    swen = [ROOT / "bin/swen", ROOT / "bin/swen-terminal"]
    ghostty = Path(shutil.which("ghostty")).resolve()
    ours, theirs = libraries(*swen), libraries(ghostty)
    own = swen + [p for p in ours if p.name.startswith("libghostty-vt")]
    shared = [p for p in ghostty.parents[1].glob("share/ghostty/**/*") if p.is_file()]
    print(f"Own files: Swen {size(own):.1f} MiB (with libghostty-vt), Ghostty {size([ghostty, *shared]):.1f}")
    print(f"Linked libraries: Swen {len(ours)}, {size(ours):.1f} MiB; Ghostty {len(theirs)}, {size(theirs):.1f}; "
          f"both use {len(ours & theirs)}")


def profile_scroll(args):
    # Keep stats output and screenshots out of ordinary CPU comparisons.
    with tempfile.TemporaryDirectory(prefix="swen-profile-") as tmp, wayland(tmp, args.device, args.scale) as (env, _), tempfile.TemporaryFile() as stats:
        with session("Swen", env, tmp, True, args.profile_scroll, stats) as (conn, _):
            conn.sendall(b"r")
            time.sleep(1)
            for _ in range(args.frames + 5):
                conn.sendall(b"s")
                time.sleep(.05)
            time.sleep(.3)
        stats.seek(0)
        pattern = rb"move (\d+) bytes in (\d+) ns, submit (\d+) ns, (\d+) us"
        samples = [tuple(map(int, m)) for m in re.findall(pattern, stats.read()) if int(m[1])]
    if len(samples) != args.frames + 5:
        raise RuntimeError(f"expected {args.frames + 5} scrolls, got {len(samples)}")
    sizes, moves, submits, draws = zip(*samples[5:])
    print(f"{args.frames} scrolls, copied {sum(sizes)} bytes total, median {statistics.median(sizes)} bytes")
    print(f"Median scroll setup and copy {statistics.median(moves)/1000:.1f} us, "
          f"Wayland submission {statistics.median(submits)/1000:.1f} us, draw including both {statistics.median(draws)} us")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--frames", type=int, default=60)
    parser.add_argument("--rounds", type=int, default=3)
    parser.add_argument("--verbose", action="store_true")
    parser.add_argument("--wayland", action="store_true", help="private GPU-backed Sway instead of Xvfb")
    parser.add_argument("--scale", type=int, default=1, help="pixels to a unit on the private Sway")
    parser.add_argument("--cases", default=",".join(CASES), help="which of these to run on Wayland (default: all)")
    parser.add_argument("--device", default="/dev/dri/renderD128")
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--profile-scroll", metavar="BINARY",
                       help="profile Swen pixel movement and Wayland submission with --stats")
    modes.add_argument("--layout-compare", "--pixel-compare", metavar="BINARY",
                       help="compare scrolling against a previous ScrollText build and Ghostty")
    modes.add_argument("--scroll-compare", action="store_true",
                       help="Wayland scroll using ScrollText, SetText, full repaint and Ghostty")
    modes.add_argument("--footprint", action="store_true", help="memory, threads and size on disk, on the private Sway")
    args = parser.parse_args()
    args.cases = args.cases.split(",")
    if unknown := set(args.cases) - set(CASES):
        parser.error(f"no case called {', '.join(sorted(unknown))}")
    if args.scroll_compare or args.layout_compare:
        args.wayland = True
        args.cases = ["scroll"]
    run = footprint_trial if args.footprint else wayland_trial if args.wayland else trial
    if args.frames<1 or args.rounds<1:
        parser.error("positive frames and rounds required")
    if args.profile_scroll:
        return profile_scroll(args)
    runs = {"Swen": [], "Ghostty": []}
    if args.footprint:
        runs[BARE] = []
        print_sizes()
    if args.layout_compare:
        runs["Before"] = []
    elif args.scroll_compare:
        runs["SetText"] = []
        runs["Repaint"] = []
    for n in range(args.rounds):
        order = list(runs)
        start = n % len(order)
        for name in order[start:] + order[:start]:
            runs[name].append(run(name, args))
    if args.footprint:
        print("Medians: private MiB, PSS MiB, GPU MiB, threads. Settled is a second after the flood")
    else:
        print("Medians: terminal CPU, Sway CPU, terminal GPU, Sway GPU, combined CPU, combined GPU (ms per update); private MiB. "
              "The flood is in total, then the ms to accept it. Last, the range of the terminal CPU" if args.wayland else
              "Medians: terminal CPU ms, Xvfb CPU ms, request-to-X ms; private MiB")
    for name, trials in runs.items():
        for key in trials[0]:
            values = [round(statistics.median(v), 3) for v in zip(*(t[key] for t in trials))]
            first = [t[key][0] for t in trials]
            print(name, key, *values, *([f"({min(first):.3f}-{max(first):.3f})"] if run is wayland_trial and key != "MiB" else []))


if __name__ == "__main__":
    main()
