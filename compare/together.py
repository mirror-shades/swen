#!/usr/bin/env python3
"""Compares many apps open at once: one Swen that serves them all, and as many
Qt programs.

    compare/together.py [apps] [boxes] [--rounds=3]

Every app fills a 1280x720 window, so they lie on top of each other as on a desktop
of full-size windows. Build with race.py first. CPU is that of all the programs and
of the X server, in ms for each second.
"""
import importlib.util, os, statistics, subprocess, sys, tempfile, time

spec = importlib.util.spec_from_file_location("race", os.path.join(os.path.dirname(os.path.abspath(__file__)), "race.py"))
race = importlib.util.module_from_spec(spec)
spec.loader.exec_module(race)
SECONDS = 2


def run(kind, apps, count, case, env, server, tmp):
    env, page, all_ = dict(env), f"{tmp}/{count}.swen", []
    try:
        if kind == "Swen":
            with open(tmp + "/desk.swen", "w") as f:
                f.write("root { system {} desktop { size (1280, 720) } }")
            all_.append(subprocess.Popen(race.pinned([f"{race.BIN}/swen", "run", f.name, "--size", "1280x720"]), env=env, stderr=subprocess.PIPE, text=True))
            while "apps connect at" not in (line := all_[0].stderr.readline()):
                assert line, "swen stopped"
            env["SWEN_SOCKET"] = line.split(" at ")[1].strip()
            command = [f"{race.BIN}/swen-race", "app", page, str(count), str((SECONDS + 3) * 1000), case]
        else:
            command = [f"{race.BIN}/race-widgets", str(count), str((SECONDS + 3) * 1000), case]
        mine = [subprocess.Popen(race.pinned(command), env=env, stdout=subprocess.PIPE, text=True, bufsize=1) for _ in range(apps)]
        all_ += mine
        out = {}
        for p in mine:
            assert p.stdout.readline().startswith("ready"), f"{kind} failed"
        out["start"] = sum(race.cpu(p.pid) for p in all_) * 1e3
        for p in mine:
            assert p.stdout.readline().startswith("start"), f"{kind} failed"
        time.sleep(0.5)
        out["mb"] = sum(race.memory(p.pid) for p in all_)
        before, there, t = sum(race.cpu(p.pid) for p in all_), race.cpu(server), time.time()
        time.sleep(SECONDS)
        took = time.time() - t
        out["cpu"] = (sum(race.cpu(p.pid) for p in all_) - before) * 1e3 / took
        out["server"] = (race.cpu(server) - there) * 1e3 / took
        return out
    finally:
        for p in all_[::-1]:
            p.kill()
            p.wait()


def main():
    numbers = [int(a) for a in sys.argv[1:] if a.isdigit()]
    apps, count = (numbers + [10, 500][len(numbers):])[:2]
    r, w = os.pipe()
    server = subprocess.Popen(["taskset", "-c", "0", "Xvfb", f":{100 + os.getpid() % 20000}", "-displayfd", str(w), "-screen", "0", "1280x720x24", "-nolisten", "tcp", "-noreset"],
                              pass_fds=[w], stderr=subprocess.DEVNULL)
    os.close(w)
    display = ":" + os.read(r, 16).decode().strip()
    got = {}
    try:
        with tempfile.TemporaryDirectory(prefix="swen-") as tmp:
            env = {k: v for k, v in os.environ.items() if k not in ("WAYLAND_DISPLAY", "SWEN_SOCKET")}
            env.update(DISPLAY=display, XDG_RUNTIME_DIR=tmp, QT_QPA_PLATFORM="xcb", QT_QPA_PLATFORMTHEME="", QT_LOGGING_RULES="*=false",
                       SDL_VIDEODRIVER="x11", SDL_FRAMEBUFFER_ACCELERATION="0")
            race.markup(f"{tmp}/{count}.swen", count)
            for turn in range(int(race.option("rounds", 3))):
                for kind in ("Swen", "Qt Widgets")[:: 1 if turn % 2 == 0 else -1]:
                    for case in ("idle", "tick"):
                        got.setdefault((kind, case), []).append(run(kind, apps, count, case, env, server.pid, tmp))
    finally:
        server.terminate()
        server.wait()
    middle = lambda kind, case, k: statistics.median(g[k] for g in got[kind, case])
    print(f"{apps} apps of {count} boxes, medians of {len(got['Swen', 'idle'])} runs")
    for kind in ("Swen", "Qt Widgets"):
        print(f"{kind:12} memory {middle(kind, 'idle', 'mb'):4.0f} MB   start {middle(kind, 'idle', 'start'):5.0f} ms CPU   idle {middle(kind, 'idle', 'cpu'):5.2f} + {middle(kind, 'idle', 'server'):.2f} ms/s"
              f"   a word in each, 60 times a second {middle(kind, 'tick', 'cpu'):6.1f} + {middle(kind, 'tick', 'server'):.1f} ms/s")


main()
