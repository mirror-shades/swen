#!/usr/bin/env python3
"""Compares Swen with Qt Widgets and Qt Quick in detail.

    doxa run build.doxa; doxa run build.doxa -- race
    compare/race.py [count] [--rounds=3] [--ms=350] [--cases=word,drag] [--shots=DIR]

A 1280x720 window with `count` coloured boxes, a word in each; 500 fit and the
rest are below the edge. In every case the next change follows as soon as the
last is painted, for `ms` milliseconds:
  word     one visible word changes
  drag     one box moves over the others
  scroll   the whole grid moves by three pixels
  churn    20 visible boxes are removed and 20 made in their place
  words    every visible word changes
  colours  every box changes its colour
  round    the same, with rounded corners
  clear    the same, half transparent
  pile     100 half transparent boxes of 640x360 over each other change colour

Swen is measured twice: drawing by itself, and as an app in its own process next
to a running Swen, where both processes count. Everything draws on the CPU into
an off-screen X server. CPU time is what the kernel counts, the X server's
included; the time of a change is by the clock, measured in the program.
"""
import json, os, signal, statistics, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
BIN = os.path.join(HERE, "..", "bin")
CASES = ["word", "drag", "scroll", "churn", "words", "colours", "round", "clear", "pile"]


def option(name, default):
    return next((a.split("=", 1)[1] for a in sys.argv if a.startswith(f"--{name}=")), default)


def cpu(pid):
    return time.clock_gettime((~pid << 3) | 2)


def memory(pid):
    for line in open(f"/proc/{pid}/smaps_rollup"):
        if line.startswith("Pss:"):
            return int(line.split()[1]) / 1024


def build():
    jobs = []
    for name, package in (("widgets", "Qt6Widgets"), ("quick", "Qt6Quick")):
        flags = subprocess.check_output(["pkg-config", "--cflags", "--libs", package], text=True).split()
        jobs.append(subprocess.Popen(["g++", "-O2", "-fPIC", f"{HERE}/race_{name}.cpp", "-o", f"{BIN}/race-{name}", *flags]))
    if any([j.wait() for j in jobs]):
        sys.exit("cannot build a comparison program")


def markup(path, count):
    with open(path, "w") as f:
        f.write("app { id a size (1280, 720) background (40, 50, 60, 255) nodes [ container { id 300000 nodes [\n")
        for i in range(count):
            f.write(f"rect {{ id {i} position ({i % 20 * 64}, {i // 20 * 28}) size (60, 24) background ({i % 16 * 12}, 90, 120, 255) "
                    f'nodes [ text {{ id {100000 + i} position (0, 5) text_size 12 color (255, 255, 255, 255) body "n {i}" }} ] }}\n')
        f.write('] } rect { id 300001 size (60, 24) background (220, 160, 40, 255) nodes [ text { position (0, 5) text_size 12 color (255, 255, 255, 255) body "drag" } ] } ] }')


def pinned(command):
    # The programs on one core and the X server on the other.
    return ["taskset", "-c", "2", *command]


def run(name, count, ms, cases, env, server, tmp, shots):
    env, beside = dict(env), None
    if name == "Swen app":
        with open(tmp + "/desk.swen", "w") as f:
            f.write("root { system {} desktop { size (1280, 720) } }")
        beside = subprocess.Popen(pinned([f"{BIN}/swen", "run", f.name, "--size", "1280x720"]), env=env, stderr=subprocess.PIPE, text=True)
        while "apps connect at" not in (line := beside.stderr.readline()):
            assert line, "swen stopped"
        env["SWEN_SOCKET"] = line.split(" at ")[1].strip()
        time.sleep(0.7)
    page = f"{tmp}/{count}.swen"
    command = {"Swen": [f"{BIN}/swen-race", "own", page, str(count), str(ms), *cases],
               "Swen app": [f"{BIN}/swen-race", "app", page, str(count), str(ms), *cases],
               "Qt Widgets": [f"{BIN}/race-widgets", str(count), str(ms), *cases],
               "Qt Quick": [f"{BIN}/race-quick", str(count), str(ms), *cases]}[name]
    p = subprocess.Popen(pinned(command), env=env, stdout=subprocess.PIPE, text=True, bufsize=1)
    pids = [p.pid] + ([beside.pid] if beside else [])
    out, began = {}, None
    try:
        for line in p.stdout:
            what, *rest = line.split()
            if what == "ready":
                time.sleep(0.1)
                out["start"] = {"cpu": sum(map(cpu, pids)) * 1e3, "mb": sum(map(memory, pids))}
            elif what == "start":
                began = sum(map(cpu, pids)), cpu(server)
            elif what == "end":
                time.sleep(0.12)  # for the X server to finish
                own, there = sum(map(cpu, pids)) - began[0], cpu(server) - began[1]
                took = sorted(int(t) / 1e3 for t in rest[1:])
                n = len(took)
                out[rest[0]] = {"cpu": own * 1e3 / n, "server": there * 1e3 / n, "median": took[n // 2],
                                "p99": took[min(n - 1, n * 99 // 100)], "most": took[-1], "frames": n,
                                "mb": sum(map(memory, pids))}
                if shots:
                    from PIL import ImageGrab
                    ImageGrab.grab(xdisplay=env["DISPLAY"]).convert("RGB").save(f"{shots}/{name.replace(' ', '')}-{rest[0]}.png")
        if p.wait() or len(out) != len(cases) + 1:
            sys.exit(f"{name} failed")
    finally:
        p.kill()
        if beside:
            beside.terminate()
            beside.wait()
    return out


def main():
    # So that the programs it started are stopped with it.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(1))
    count = next((int(a) for a in sys.argv[1:] if a.isdigit()), 500)
    rounds, ms = int(option("rounds", 3)), int(option("ms", 350))
    cases, shots = option("cases", ",".join(CASES)).split(","), option("shots", None)
    names = option("only", "Swen,Swen app,Qt Widgets,Qt Quick").split(",")
    if "--no-build" not in sys.argv:
        build()
    r, w = os.pipe()
    server = subprocess.Popen(["taskset", "-c", "0", "Xvfb", "-displayfd", str(w), "-screen", "0", "1280x720x24", "-nolisten", "tcp"],
                              pass_fds=[w], stderr=subprocess.DEVNULL)
    os.close(w)
    display = ":" + os.read(r, 16).decode().strip()
    with tempfile.TemporaryDirectory(prefix="swen-") as tmp:
        env = {k: v for k, v in os.environ.items() if k not in ("WAYLAND_DISPLAY", "SWEN_SOCKET")}
        env.update(DISPLAY=display, XDG_RUNTIME_DIR=tmp, QT_QPA_PLATFORM="xcb", QT_QPA_PLATFORMTHEME="", QT_LOGGING_RULES="*=false",
                   QSG_RENDER_LOOP="basic", QT_QPA_UPDATE_IDLE_TIME="0", SDL_VIDEODRIVER="x11", SDL_FRAMEBUFFER_ACCELERATION="0")
        markup(f"{tmp}/{count}.swen", count)
        got = {n: [] for n in names}
        try:
            for turn in range(rounds):
                # In turn, and in the other order every second time.
                for n in names if turn % 2 == 0 else names[::-1]:
                    got[n].append(run(n, count, ms, cases, env, server.pid, tmp, shots))
        finally:
            server.terminate()
            server.wait()
    middle = lambda n, case, k: statistics.median(g[case][k] for g in got[n])
    print(f"\n{count} boxes, medians of {rounds} runs\n{'':10}" + "".join(f"{n:>26}" for n in names))
    print(f"{'start':10}" + "".join(f"{middle(n, 'start', 'cpu'):12.0f} ms {middle(n, 'start', 'mb'):7.0f} MB" for n in names))
    print("CPU ms a change, X server's included (lowest-highest run) | by the clock: median / 99% / longest ms")
    for case in cases:
        row = f"{case:10}"
        for n in names:
            each = [g[case]["cpu"] + g[case]["server"] for g in got[n]]
            row += f"{statistics.median(each):9.2f} ({min(each):.2f}-{max(each):.2f})".rjust(26)
        print(row)
        if ms >= 5000:
            print(" " * 10 + "".join(f"{middle(n, case, 'frames'):.0f} changes, {middle(n, 'start', 'mb'):.1f} -> {middle(n, case, 'mb'):.1f} MB".rjust(26) for n in names))
        print(" " * 10 + "".join(f"{middle(n, case, 'median'):.2f} / {middle(n, case, 'p99'):.2f} / {max(g[case]['most'] for g in got[n]):.1f}".rjust(26) for n in names))
    if option("json", None):
        json.dump({"count": count, "got": got}, open(option("json", None), "w"))


main()
