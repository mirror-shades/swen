# Swen terminal experiment

A Linux C client runs a command on a pseudo-terminal and feeds the output to
libghostty-vt. The library handles escape sequences, cursor position and the grid.
The client reads dirty rows and compares the resulting grid with the last frame.
When the top 23 rows match the previous bottom 23 and several rows changed,
it sends a single [ScrollText](../protocol.md#scrolltext) with the new bottom row.
Other changes use SetText per changed row. The cursor is a separate rectangle.
Only cells whose raw value changed are decoded again.
The client reads all the output that is waiting before it renders, up to 64 KB, and
sends no batch until Swen reports the last one as `Shown`. Meanwhile the terminal
keeps taking output. See [the results](../performance.md#sending-only-what-can-be-seen).
When the shifted rows keep their dimensions, layout updates only the bottom row.
Swen can also reuse the previous frame's pixels for a one-line upward scroll.
Rebuild Swen for protocol v4. Set `SWEN_TERMINAL_SET_TEXT=1` to use v3 with an
older server or compare the previous behavior.

## Try it

Build Swen as described in the [main README](../readme.md). Install a C compiler,
pkg-config, libghostty-vt 1.1 with headers, and Liberation Mono. The client uses
the public C API tested with libghostty-vt 1.1.0.

```sh
terminal/build.sh
terminal/run.sh
terminal/run.sh bash --norc
```

Click inside the window to focus the shell. Type `exit` to close it.
The wrapper starts a dedicated Swen and scopes the Fontconfig override to that
process. To connect to an existing compatible instance, run `bin/swen-terminal`
directly with SWEN_SOCKET set to the path Swen printed.

For a local SDK, set VT_PREFIX to its prefix or unpack it under
`bin/vt-deps/usr` with `include/ghostty/vt.h` and `lib/libghostty-vt.so`.
The script embeds that local library directory in the binary. Rebuild after
moving the SDK. The Ghostty executable alone may lack the development files.

## Scope

This first version renders plain ASCII at 80 columns by 24 rows. It uses a 9×17
pixel cell and a 15 px font. Non-ASCII codepoints appear as question marks.
It ignores colors and styles. It supports typed text, arrows, Enter, Backspace,
Tab, Escape and Ctrl+letters. There is no resizing, mouse reporting, scrollback
UI, clipboard or full keyboard protocol. A child runs as the current user.
The PTY and socket use blocking writes, so use this prototype with cooperative
programs. Interactive shells and simple commands are the intended workload.

## Checks and benchmarks

```sh
python3 tests/terminal.py
python3 tests/frames.py
python3 compare/terminal.py --wayland
python3 compare/terminal.py --wayland --cases scroll3,flood --scale 2
python3 compare/terminal.py --footprint --rounds 1
python3 compare/terminal.py --scroll-compare --rounds 4
python3 compare/terminal.py --rounds 1 --frames 10
```

The first command uses a real PTY, a scripted child and a mock Swen connection.
The second compares every frame of a terminal that scrolls by one line and by several with
a full repaint, and takes about a minute. It needs what the Wayland benchmark needs.
The benchmarks need Python 3, Pillow, Ghostty, and a built Swen and client.
Use `--verbose` for Swen frame statistics, Ghostty logs and screenshots under
`bin/`. Leave it off for timing.

On Wayland the cases are `word`, `scroll` (one line), `scroll3`, `scroll8`, `page` and
`flood`, which is 200,000 lines without a pause. `--cases` picks some of them. The time given
for the flood is until the terminal has accepted it, not until its end is on the screen.
`--footprint` shows private memory, PSS, GPU memory and threads when idle, after some updates,
and 0.2 and 1.2 seconds after a flood, for Swen and for Ghostty with and without scrollback.
It also adds up the programs' files and the libraries they link.

`--scroll-compare` runs just the Wayland scroll workload and rotates the order
of Swen with ScrollText, Ghostty, Swen with SetText and pixel copying (SetText),
and SetText with `--no-scroll-copy` (Repaint). Four rounds put each mode in each
position once.
After timing, the benchmark saves the scrolled pixels, clears the screen and
reconstructs the expected lines from the request count. The two pictures must
match byte for byte. See [scroll results](../performance.md#sending-one-row).

To isolate layout changes, pass `--layout-compare bin/swen-before-layout`
with a saved Swen binary that supports ScrollText. The benchmark rotates
the current build, Ghostty and the saved build over three or more rounds.
See [layout results](../performance.md#laying-out-one-row).

The Wayland run uses a private headless Sway, grim, GLES2 and a DRM device with
Linux `drm-engine-render` counters. Select it with `--device /dev/dri/renderD128`.
It uses Sway on PATH or a local install under `bin/wayland-deps/usr`.
`--scale 2` gives that display two pixels to a unit.
Direct scanout is disabled for consistent composition. Before each timed workload,
it checks the visible result with a screenshot of the private display. The test
compares thresholded rows to check that a scroll moves 23 lines, a word changes
only the final line and a repaint changes the page.

The X11 run uses Xvfb, Xlib and Xtst. It forces software OpenGL. It samples the
last row to time a request through to X11, then measures CPU in a separate pass.
Software OpenGL makes this an unsuitable estimate of GPU-backed Ghostty's CPU
use. See [performance.md](../performance.md#terminal-experiment) for the hardware run.
