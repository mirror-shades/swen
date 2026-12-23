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
and, with --cases=more:
  spread   20 boxes far apart change colour
  under    every word changes, below something opaque that covers the window
  tabs     the whole grid is hidden, and shown again
  fade     the whole grid changes its opacity
  log      40 lines of 140 letters move up by one, and nothing else is there
  tick     as word, but 60 times a second, so that the processor rests between
  flood    as drag, 1000 steps a second, and nobody waits for them to be shown
  idle     nothing happens for a second

With --check nothing is timed: every case makes three changes, and the pictures are
compared, as a program that shows something else has not done the same work. This
needs PIL.

Swen is measured twice: drawing by itself, and as an app in its own process next
to a running Swen, where both processes count. That one draws every change by
itself (--hz 0), except where a case sets the pace. Everything draws on the CPU into
an off-screen X server. CPU time is what the kernel counts, the X server's
included; the time of a change is by the clock, measured in the program.
"""
import json, os, signal, statistics, subprocess, sys, tempfile, threading, time

HERE = os.path.dirname(os.path.abspath(__file__))
BIN = os.path.join(HERE, "..", "bin")
CASES = ["word", "drag", "scroll", "churn", "words", "colours", "round", "clear", "pile"]
MORE = ["spread", "under", "tabs", "fade", "log", "tick", "flood", "idle"]
# In these an app sets the pace, and Qt may gather changes as it does by default.
PACED = ["tick", "flood", "idle"]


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
        f.write('] } rect { id 300001 size (60, 24) background (220, 160, 40, 255) nodes [ text { position (0, 5) text_size 12 color (255, 255, 255, 255) body "drag" } ] }'
                ' rect { id 300002 size (1280, 720) visible false background (90, 90, 90, 255) }'
                ' rect { id 300003 size (1280, 720) visible false background (24, 26, 30, 255) nodes [')
        for i in range(40):
            f.write(f' text {{ id {310000 + i} position (8, {i * 18}) text_size 14 color (210, 210, 210, 255) }}')
        f.write(' ] } ] }')


def pinned(command):
    # The programs on one core and the X server on the other.
    return ["taskset", "-c", "2", *command]


def run(name, count, ms, cases, env, server, tmp, shots):
    # Each kind of case in a new process, as some leave the boxes changed.
    out, groups = {}, (CASES, [c for c in MORE if c not in PACED], PACED)
    for some in ([c for c in cases if c in group] for group in groups):
        if some:
            own = {k: v for k, v in env.items() if k != "QT_QPA_UPDATE_IDLE_TIME" or some[0] not in PACED}
            out.update(run_some(name, count, ms, some, own, server, tmp, shots))
    return out


def run_some(name, count, ms, cases, env, server, tmp, shots):
    env, beside = dict(env), None
    if name == "Swen app":
        with open(tmp + "/desk.swen", "w") as f:
            f.write("root { system {} desktop { size (1280, 720) } }")
        beside = subprocess.Popen(pinned([f"{BIN}/swen", "run", f.name, "--size", "1280x720", *["--hz", "0"] * (cases[0] not in PACED)]), env=env, stderr=subprocess.PIPE, text=True)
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
    # A program that waits for a frame that never comes is stopped.
    limit = threading.Timer(60 + len(cases) * (5 + ms / 500), p.kill)
    limit.start()
    try:
        for line in p.stdout:
            what, *rest = line.split()
            if what == "ready":
                time.sleep(0.1)
                out["start"] = {"cpu": sum(map(cpu, pids)) * 1e3, "mb": sum(map(memory, pids))}
            elif what == "start":
                began = sum(map(cpu, pids)), cpu(server)
            elif what == "frames":
                shown = int(rest[0])
            elif what == "end":
                time.sleep(0.12)  # for the X server to finish
                if shots:  # until it no longer has work, while the program waits
                    p.send_signal(signal.SIGSTOP)
                    last = -1
                    while last != (last := cpu(server)):
                        time.sleep(0.05)
                own, there = sum(map(cpu, pids)) - began[0], cpu(server) - began[1]
                took = sorted(int(t) / 1e3 for t in rest[1:])
                n = len(took)
                out[rest[0]] = {"cpu": own * 1e3 / n, "server": there * 1e3 / n, "median": took[n // 2],
                                "p99": took[min(n - 1, n * 99 // 100)], "most": took[-1], "frames": n, "shown": shown,
                                "mb": sum(map(memory, pids))}
                if shots:
                    from PIL import ImageGrab
                    ImageGrab.grab(xdisplay=env["DISPLAY"]).convert("RGB").save(f"{shots}/{name.replace(' ', '')}-{rest[0]}.png")
                    p.send_signal(signal.SIGCONT)
        if p.wait() or len(out) != len(cases) + 1:
            sys.exit(f"{name} failed after {', '.join(out) or 'nothing'}")
    finally:
        limit.cancel()
        p.kill()
        if beside:
            beside.terminate()
            beside.wait()
    return out


def compare_pictures(shots, names, cases):
    """Prints how far each program's pictures are from those of the first: the largest
    difference in red, green or blue, averaged over blocks of 16x16 pixels, as letters
    are smoothed a little differently everywhere. The lines of the log differ more, as
    their letters are set about 1% wider in Swen."""
    from PIL import Image, ImageChops
    block = lambda name, case: Image.open(f"{shots}/{name.replace(' ', '')}-{case}.png").resize((80, 45), Image.BOX)
    print(f"largest difference from {names[0]}, of 255")
    wrong = 0
    for case in cases:
        off = [max(most for _, most in ImageChops.difference(block(names[0], case), block(n, case)).getextrema()) for n in names[1:]]
        bad = [v > (45 if case == "log" else 16) for v in off]
        wrong += sum(bad)
        print(f"{case:10}" + "".join(f"{n} {v}{' WRONG' if b else ''}".rjust(26) for n, v, b in zip(names[1:], off, bad)))
    return wrong


def main():
    # So that the programs it started are stopped with it.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(1))
    count = next((int(a) for a in sys.argv[1:] if a.isdigit()), 500)
    rounds, ms = int(option("rounds", 3)), int(option("ms", 350))
    cases, shots = option("cases", ",".join(CASES)), option("shots", None)
    cases = {"more": MORE, "all": CASES + MORE}.get(cases) or cases.split(",")
    if unknown := set(cases) - set(CASES + MORE):
        sys.exit(f"no such case: {', '.join(unknown)}")
    names = option("only", "Swen,Swen app,Qt Widgets,Qt Quick").split(",")
    check = "--check" in sys.argv
    if check:
        rounds, ms = 1, 0
    if "--no-build" not in sys.argv:
        build()
    r, w = os.pipe()
    server = subprocess.Popen(["taskset", "-c", "0", "Xvfb", f":{100 + os.getpid() % 20000}", "-displayfd", str(w), "-screen", "0", "1280x720x24", "-nolisten", "tcp", "-noreset"],
                              pass_fds=[w], stderr=subprocess.DEVNULL)
    os.close(w)
    display = ":" + os.read(r, 16).decode().strip()
    with tempfile.TemporaryDirectory(prefix="swen-") as tmp:
        env = {k: v for k, v in os.environ.items() if k not in ("WAYLAND_DISPLAY", "SWEN_SOCKET")}
        env.update(DISPLAY=display, XDG_RUNTIME_DIR=tmp, QT_QPA_PLATFORM="xcb", QT_QPA_PLATFORMTHEME="", QT_LOGGING_RULES="*=false",
                   QSG_RENDER_LOOP="basic", QT_QPA_UPDATE_IDLE_TIME="0", SDL_VIDEODRIVER="x11", SDL_FRAMEBUFFER_ACCELERATION="0")
        markup(f"{tmp}/{count}.swen", count)
        shots = shots or (tmp if check else None)
        got = {n: [] for n in names}
        try:
            for turn in range(rounds):
                # In turn, and in the other order every second time.
                for n in names if turn % 2 == 0 else names[::-1]:
                    got[n].append(run(n, count, ms, cases, env, server.pid, tmp, shots))
        finally:
            server.terminate()
            server.wait()
        if check:
            sys.exit(compare_pictures(shots, names, cases))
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
        if case == "flood":
            print(" " * 10 + "".join(f"{middle(n, case, 'frames'):.0f} changes, {middle(n, case, 'shown'):.0f} frames".rjust(26) for n in names))
        elif case != "idle":
            print(" " * 10 + "".join(f"{middle(n, case, 'median'):.2f} / {middle(n, case, 'p99'):.2f} / {max(g[case]['most'] for g in got[n]):.1f}".rjust(26) for n in names))
    if option("json", None):
        json.dump({"count": count, "got": got}, open(option("json", None), "w"))


if __name__ == "__main__":
    main()
