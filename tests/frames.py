#!/usr/bin/env python3
"""Compares every frame of a scrolling terminal with one that is painted anew.

Runs on a private headless Sway, at scales 1 and 2, for pages that the GPU reads in place
and for those that the server copies. It also fails if no pixels were reused: the way back
to copying draws the same picture. Needs what compare/terminal.py --wayland needs.
"""
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import re
import socket
import subprocess
import sys
import tempfile
import time


def line(i):
    return b"%04d " % i + bytes([65 + i % 26]) * (20 + i * 7 % 50)


def writer(path):
    import tty
    tty.setraw(0)
    with socket.socket(socket.AF_UNIX) as s:
        s.connect(path)
        s.sendall(bytes(os.get_terminal_size()))
        i = 23
        while step := s.recv(1):
            if step == b"r":
                data = b"\033[?25h\033[2J\033[H" + b"\r\n".join(line(j) for j in range(24))
            elif step == b"s":
                i += 1
                data = b"\033[24;1H\r\n" + line(i)
            elif step == b"e":
                data = b"\033[9;4Hedit %d\033[24;30H" % i
            else:
                data = {b"h": b"\033[?25l", b"v": b"\033[?25h"}[step]
            os.write(1, data)


if sys.argv[1:2] == ["--writer"]:
    writer(sys.argv[2])
    sys.exit()

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "compare"))
import terminal

terminal.HERE = os.path.abspath(__file__)
DEVICE = "/dev/dri/renderD128"
# Long enough for a page to run out of room several times. Then the cursor goes and
# comes back, and edits come between.
STEPS = b"r" + b"s" * 30 + b"h" + b"s" * 10 + b"v" + b"sss" + b"e" + b"ssss" + b"hsvshsvs" + b"ese" + b"s" * 8


def run(kind, scale):
    """The picture after every step, and the bytes moved in every frame with a scroll."""
    with tempfile.TemporaryDirectory(prefix="swen-frames-") as tmp, \
            terminal.wayland(tmp, DEVICE, scale) as (env, _), tempfile.TemporaryFile() as stats:
        swen = "bin/swen"
        if kind == "copied":
            # Without udmabuf in its view of /dev, Swen uses plain wl_shm.
            swen = tmp + "/swen"
            Path(swen).write_text("#!/bin/sh\nexec unshare -Urm sh -c "
                                  "'mount --bind /dev/null /dev/udmabuf && exec bin/swen \"$@\"' sh \"$@\"\n")
            os.chmod(swen, 0o755)
        shots = []
        with terminal.session("Repaint" if kind == "repaint" else "Swen", env, tmp, True, swen, stats) as (conn, _):
            def grab():
                return subprocess.check_output(["grim", "-t", "ppm", "-"], env=env)
            time.sleep(.3)
            for step in STEPS:
                conn.sendall(bytes([step]))
                time.sleep(.12)
                shot = grab()
                for _ in range(10):
                    time.sleep(.03)
                    last, shot = shot, grab()
                    if shot == last:
                        break
                shots.append(shot)
        stats.seek(0)
        frames = re.findall(rb"(\d+) scroll copies so far, move (\d+) bytes", stats.read())
        before = [0] + [int(n) for n, _ in frames]
        return shots, [int(b) for (n, b), old in zip(frames, before) if int(n) > old]


def main():
    kinds = ["copied"]
    if os.access("/dev/udmabuf", os.R_OK | os.W_OK):
        kinds.append("in place")
    else:
        print("no access to /dev/udmabuf: pages that the GPU reads in place are not tested")
    cases = [(kind, scale) for scale in (2, 1) for kind in ["repaint"] + kinds]
    with ThreadPoolExecutor(3) as pool:
        results = dict(zip(cases, pool.map(lambda case: run(*case), cases)))
    good = True
    for scale in (1, 2):
        right, moved = results["repaint", scale]
        assert not moved and len(set(right)) == len(STEPS), "the steps must all look different"
        assert right[0].split(b"\n", 2)[1] == b"%d %d" % (720 * scale, 408 * scale)
        row = 17 * scale * 720 * scale * 4 * 1.1
        for kind in kinds:
            shots, moved = results[kind, scale]
            wrong = [i for i, (a, b) in enumerate(zip(shots, right)) if a != b]
            slid = sum(b <= row for b in moved)
            ok = not wrong and slid * 2 >= len(moved) > 40
            good = good and ok
            print(f"scale {scale}, {kind}: {len(shots)} frames, {len(wrong)} differ {wrong[:5]}, "
                  f"{slid} of {len(moved)} scrolls copied a row or less: {'ok' if ok else 'FAILED'}")
    return not good


if __name__ == "__main__":
    sys.exit(main())
