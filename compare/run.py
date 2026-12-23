#!/usr/bin/env python3
"""Compares Swen with GTK 4 and Qt 6 Widgets on the same interface.

    doxa run build.doxa; doxa run build.doxa -- compare

A 1280x720 window holds a grid of coloured boxes with a word in each. 500 fit;
the rest are below the window's edge. Each program:
  starts, then does nothing for 1 s                       (idle)
  changes one visible word, 120 times, one every 16 ms    (one)
  changes every box's colour, 10 times, one every 33 ms   (all)
A change waits until the one before it has been painted.

Everything draws on the CPU into an off-screen X server, so nothing opens on
the desktop and no GPU helps anyone. Figures are CPU time, all threads, as the
kernel counts it from outside; "server" is what the X server spent on top.
"""
import json, os, statistics, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
BIN = os.path.join(HERE, "..", "bin")
SIZES = [100, 1000, 10000]
ROUNDS = 3


def cpu(pid):
    """CPU seconds used by a process, exited threads included."""
    return time.clock_gettime((~pid << 3) | 2)


def pss(pid):
    with open(f"/proc/{pid}/smaps_rollup") as f:
        kb = {l.split(":")[0]: int(l.split()[1]) for l in f if l.endswith("kB\n")}
    return kb["Pss"], kb["Private_Dirty"] + kb["Private_Clean"]


def build():
    def flags(p):
        return subprocess.check_output(["pkg-config", "--cflags", "--libs", p], text=True).split()
    jobs = [
        ["gcc", "-O2", f"{HERE}/gtk.c", "-o", f"{BIN}/compare-gtk", *flags("gtk4")],
        ["g++", "-O2", "-fPIC", f"{HERE}/qt.cpp", "-o", f"{BIN}/compare-qt", *flags("Qt6Widgets")],
    ]
    for p in [subprocess.Popen(j) for j in jobs]:
        if p.wait():
            sys.exit("cannot build a comparison program")


def markup(path, count):
    with open(path, "w") as f:
        f.write("root { system { app { id grid size (1280, 720) background (40, 50, 60, 255) nodes [\n")
        for i in range(count):
            f.write(f'rect {{ id b{i} position ({i % 20 * 64}, {i // 20 * 28}) size (60, 24) background ({i % 16 * 12}, 90, 120, 255) '
                    f'nodes [ text {{ id t{i} position (0, 5) text_size 12 color (255, 255, 255, 255) body "n {i}" }} ] }}\n')
        f.write("] } } desktop { size (1280, 720) } }\n")


def measure(command, env, server, shot=None):
    p = subprocess.Popen(command, env=env, stdout=subprocess.PIPE, text=True, bufsize=1)
    at, out = {}, {}
    for line in p.stdout:
        what, frames = line.split()
        at[what] = (cpu(p.pid), cpu(server), int(frames))
        if what == "ready":
            out["start_ms"] = at[what][0] * 1e3
            out["pss_mb"], out["private_mb"] = (v / 1024 for v in pss(p.pid))
            if shot:
                from PIL import ImageGrab
                ImageGrab.grab(xdisplay=env["DISPLAY"]).save(shot)
    if p.wait() or "all-end" not in at:
        sys.exit(f"{command[0]} failed")
    out["idle_ms_per_s"] = (at["one-start"][0] - at["ready"][0]) * 1e3
    for k in ("one", "all"):
        a, b = at[k + "-start"], at[k + "-end"]
        if b[2] != (120 if k == "one" else 10):
            sys.exit(f"{command[0]} painted {b[2]} frames for {k}")
        out[k + "_ms"] = (b[0] - a[0]) * 1e3 / b[2]
        out[k + "_server_ms"] = (b[1] - a[1]) * 1e3 / b[2]
    return out


def swen_idle(path, env):
    """The real program with nothing to do: the comparison program only sleeps."""
    p = subprocess.Popen([f"{BIN}/swen", "run", path, "--size", "1280x720"], env=env)
    # Until it has loaded, however slow the processor is running.
    last = -1
    while cpu(p.pid) - last > 0.001:
        last = cpu(p.pid)
        time.sleep(0.5)
    a = cpu(p.pid)
    time.sleep(1)
    b = cpu(p.pid)
    p.kill()
    p.wait()
    return (b - a) * 1e3


def main():
    sizes = [int(a) for a in sys.argv[1:] if a.isdigit()] or SIZES
    shots = next((a.split("=")[1] for a in sys.argv if a.startswith("--shots=")), None)
    build()
    r, w = os.pipe()
    server = subprocess.Popen(["Xvfb", f":{100 + os.getpid() % 20000}", "-displayfd", str(w), "-screen", "0", "1280x720x24", "-nolisten", "tcp", "-noreset"],
                              pass_fds=[w], stderr=subprocess.DEVNULL)
    os.close(w)
    display = ":" + os.read(r, 16).decode().strip()
    env = {k: v for k, v in os.environ.items() if k != "WAYLAND_DISPLAY"}
    env.update(DISPLAY=display, GDK_BACKEND="x11", GSK_RENDERER="cairo", GDK_DISABLE="gl,vulkan", QT_QPA_PLATFORM="xcb",
               SDL_VIDEODRIVER="x11", SDL_RENDER_DRIVER="software",
               SDL_FRAMEBUFFER_ACCELERATION="0",  # or SDL draws through emulated OpenGL
               QT_LOGGING_RULES="*=false",
               GTK_A11Y="none", QT_QPA_PLATFORMTHEME="")
    results = []
    try:
        with tempfile.TemporaryDirectory() as tmp:
            for count in sizes:
                page = f"{tmp}/{count}.swen"
                markup(page, count)
                commands = {"Swen": [f"{BIN}/swen-compare", page, str(count)],
                            "GTK 4": [f"{BIN}/compare-gtk", str(count)],
                            "Qt 6": [f"{BIN}/compare-qt", str(count)]}
                runs = {k: [] for k in commands}
                for n in range(ROUNDS):
                    for name, command in commands.items():
                        shot = f"{shots}/{name[:3].strip()}-{count}.png" if shots and n == 0 else None
                        got = measure(command, env, server.pid, shot)
                        if name == "Swen":
                            if n == 0:
                                idle = swen_idle(page, env)
                            got["idle_ms_per_s"] = idle
                        runs[name].append(got)
                print(f"\n{count} boxes    start ms  memory MB (own)  idle ms/s   one ms (+server)    all ms (+server)")
                for name, got in runs.items():
                    m = {k: statistics.median(g[k] for g in got) for k in got[0]}
                    results.append({"system": name, "boxes": count, **m,
                                    "one_range": [min(g["one_ms"] for g in got), max(g["one_ms"] for g in got)]})
                    print(f"{name:10} {m['start_ms']:10.0f} {m['pss_mb']:8.0f} ({m['private_mb']:.0f}) {m['idle_ms_per_s']:11.2f}"
                          f" {m['one_ms']:10.2f} (+{m['one_server_ms']:.2f}) {m['all_ms']:12.2f} (+{m['all_server_ms']:.2f})", flush=True)
    finally:
        server.terminate()
        server.wait()
    if "--json" in sys.argv:
        print(json.dumps(results))


main()
