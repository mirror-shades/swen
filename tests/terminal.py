#!/usr/bin/env python3
"""Exercise the real PTY and libghostty-vt with a small Swen protocol peer."""
import os
from pathlib import Path
import select
import socket
import struct
import subprocess
import sys
import tempfile
import tty


def row(i):
    return bytes([65+i])*75


def child():
    tty.setraw(0)
    assert os.get_terminal_size() == (80, 24)
    os.write(1, b"\033[?25lready")
    # Typed text, Backspace, Up, Ctrl+C and Enter.
    assert sys.stdin.buffer.read(8) == b"ok\x7f\x1b[A\x03\r"
    os.write(1, b"\033[2;1Htest\033[2DOK")
    assert sys.stdin.buffer.read(1) == b"x"
    os.write(1, b"\033[H" + b"\r\n".join(row(i) for i in range(24)))
    assert sys.stdin.buffer.read(1) == b"y"
    os.write(1, b"\r\n" + row(24))
    assert sys.stdin.buffer.read(1) == b"z"
    os.write(1, b"\r\n" + row(25) + b"\033[1;1H!")
    for text in (b"\033[5;1Hone", b"\033[5;1Htwo", b"\033[6;1Hsix"):
        assert sys.stdin.buffer.read(1) == b"h"
        os.write(1, text)
    assert sys.stdin.buffer.read(1) == b"q"


def shown(conn, body):
    conn.sendall(struct.pack("<II", 4, 103)+body[:4])


def packet(conn, answer=True):
    size, kind = struct.unpack("<II", conn.recv(8, socket.MSG_WAITALL))
    body = conn.recv(size, socket.MSG_WAITALL)
    # As Swen does, or the client holds back what comes next.
    if kind == 3 and answer:
        shown(conn, body)
    return kind, body


def event(conn, kind, data):
    conn.sendall(struct.pack("<IIII", 8+len(data), 104, kind, 0)+data)


def key(conn, symbol, mods=0):
    for state in (1, 0):
        event(conn, 6, struct.pack("<IIII", 0, symbol, mods, state))


def check(conn, version):
    conn.settimeout(5)
    assert packet(conn) == (1, struct.pack("<II", version, 8)+b"terminal")
    kind, body = packet(conn)
    assert kind == 2 and b"events (keys)" in body
    kind, body = packet(conn)
    assert kind == 3 and struct.pack("<III", 1, 1, 5)+b"ready" in body
    event(conn, 7, struct.pack("<I", 2)+b"ok")
    key(conn, 8)
    key(conn, 1073741906)
    key(conn, ord("c"), 2)
    key(conn, 13)
    kind, body = packet(conn)
    assert kind == 3 and body[4:] == struct.pack("<III", 1, 2, 4)+b"teOK", body
    def advance(c):
        event(conn, 7, struct.pack("<I", 1)+c)
        kind, body = packet(conn)
        assert kind == 3
        return body[4:]

    def rows(start):
        return b"".join(struct.pack("<III", 1, y+1, 75)+row(start+y) for y in range(24))

    assert advance(b"x") == rows(0)
    sent = advance(b"y")
    expected = struct.pack("<III", 12, 1, 75)+row(24)+struct.pack("<I", 24)
    assert sent == (expected if version == 4 else rows(1))
    print(f"v{version} one-line scroll: {len(sent)+12} bytes including framing")
    mixed = advance(b"z")
    assert mixed == rows(2)[:12] + b"!" + rows(2)[13:], "an edit was lost during scrolling"
    # What comes before the last batch is on the screen goes into one batch.
    event(conn, 7, struct.pack("<I", 1)+b"h")
    kind, first = packet(conn, answer=False)
    assert kind == 3 and first[4:] == struct.pack("<III", 1, 5, 75)+b"one"+row(6)[3:], first
    for _ in range(2):
        event(conn, 7, struct.pack("<I", 1)+b"h")
        assert not select.select([conn], [], [], .2)[0], "a batch before the last was shown"
    shown(conn, first)
    kind, body = packet(conn)
    assert kind == 3 and body[4:] == (struct.pack("<III", 1, 5, 75)+b"two"+row(6)[3:] +
                                      struct.pack("<III", 1, 6, 75)+b"six"+row(7)[3:]), body
    event(conn, 7, struct.pack("<I", 1)+b"q")


def run(version):
    exe = Path(__file__).resolve().parents[1] / "bin/swen-terminal"
    with tempfile.TemporaryDirectory() as tmp, socket.socket(socket.AF_UNIX) as s:
        s.bind(tmp+"/swen")
        s.listen()
        s.settimeout(5)
        env = dict(os.environ, SWEN_SOCKET=s.getsockname())
        env.pop("SWEN_TERMINAL_SET_TEXT", None)
        if version == 3:
            env["SWEN_TERMINAL_SET_TEXT"] = "1"
        p = subprocess.Popen([exe, sys.executable, __file__, "--child"],
                             env=env)
        try:
            with s.accept()[0] as conn:
                check(conn, version)
                assert p.wait(5) == 0
        finally:
            if p.poll() is None:
                p.kill()
                p.wait()
    print("terminal input, cursor movement and row patches ok")


if __name__ == "__main__":
    if "--child" in sys.argv:
        child()
    else:
        run(4)
        run(3)
