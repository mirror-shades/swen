# App protocol plan

How an app in its own process shows a UI through Swen. [contract.md](./contract.md)
says what the messages mean; this says how they travel, and in what order to build
it. Steps 1 to 3 and 5 are built.

## Goals

- An app links no graphics library. It sends markup once, then small changes.
- An idle app costs no CPU, in itself or in Swen.
- No app can harm another, or make Swen's memory grow without limit.
- A one-word change stays cheaper than doing it in Qt, both processes counted.

## Decisions

| Question | Choice | Why |
| --- | --- | --- |
| Connection | A Unix stream socket, `$XDG_RUNTIME_DIR/swen-0`, for the same user only | Local, ordered, and tells Swen when an app dies |
| Framing | A length and a type before each message, 1 MB at most | A bad length is caught before anything is read |
| Encoding | Binary, little-endian. Markup stays text | Changes are frequent and small; nobody types them |
| Naming nodes | A text or a number from 0 to 2147483647, as the app likes; `17` and `"17"` are different ids. An op says the number, or -1 and then the text | A number is found in 0.02 us, a text in 0.3-0.4 |
| Waking up | One `poll` in `host.zig` on the display's connection and every app's socket | Waking SDL's own wait costs about five times as much |

**Waiting without SDL.** SDL can only wait for its own events, so an app's message
would need a second thread to wake it. Swen sleeps in `poll` instead, and calls SDL
only when the display has something. Measured with a scratch program on X11, off
screen, for a 64-byte message and its answer:

| | Round trip | CPU per message |
| --- | --- | --- |
| Socket alone | 0.13-0.15 ms | 0.05 ms |
| `poll` on both | 0.13-0.15 ms | 0.05-0.06 ms |
| A thread that wakes SDL | 0.36-0.46 ms | 0.24-0.28 ms |

No window event was lost in two runs of 400 resizes with messages arriving. Three
things to get right:

- Take every event SDL already holds before sleeping, including after presenting: SDL
  may have read it from the connection by then, and `poll` would not see it.
- SDL repeats held keys on Wayland by its own timer, so `poll` needs a short time
  limit while a key is down.
- On Wayland a wait is announced (`waitBegin`). SDL has a second thread, for moving cursors,
  that reads the same connection, and what it read for Swen stayed unseen until something
  else came: 2 or 3 of 24 resizes in a row, and keys and clicks come the same way. Now
  none of 96.
- Where SDL gives no connection to wait on, Swen looks for messages every 8 ms
  instead, which costs a little when idle.

It works on Wayland too: in a window under Hyprland, waiting cost under 0.1 ms of CPU
a second.

**Showing the picture on Wayland.** SDL always uses the GPU there; it has no other way.
A scratch version of Swen gave Wayland its pictures in shared memory instead, and
marked only the changed part. For 300 one-word changes from an app, about 60 a second,
one run each:

| CPU per change | Swen | Hyprland | Both |
| --- | --- | --- | --- |
| SDL, with the GPU | 1.4 ms | 1.0 ms | 2.4 ms |
| Shared memory | 0.7 ms | 5.0 ms | 5.7 ms |

The trial stopped there, as shared memory cost the whole system more. **The reason was SDL,
found on 2026-12-23:** when the server says that a frame was shown, SDL marks its whole surface
as changed. The next frame carries that mark, and Hyprland takes in the whole picture again
for one word.

So on Wayland the canvas is now memory shared with the server (`host.zig`, *pages*):

- Swen draws straight into it and names the parts that changed. SDL makes the window and
  brings the input, but no longer draws.
- The server gives a page back when it has read it. Hyprland does so within a frame, and one
  page is enough then. If it is late, the next frame goes to another page, which first gets
  what it missed. There are at most four; when all are out, the frame waits for one, but
  half a second at most, since a server that shows nothing of the window may keep them.
- With `udmabuf` the GPU reads the page where it is. Swen asks the server whether it takes such
  a buffer, and goes back to plain shared memory if the server or the kernel says no.
- What the server says about SDL's surface goes to a queue that nobody reads, so SDL never
  hears of shown frames after the first. The screen's scale reaches SDL another way.
- A surface of our own above SDL's works too, but Hyprland took twice as long for large
  changes. It may blur what is behind such surfaces; that is a guess.

A server without `wl_shm`, or with surfaces older than version 4, still gets SDL's way.
[What it gives](./performance.md#on-the-real-desktop-2026-12-23): one word costs 30% less than
through SDL at the same resolution, and large changes little more than half. Without
`udmabuf` those cost a third more than through SDL.

**Scale.** SDL is told not to count in pixels (`SDL_VIDEO_WAYLAND_SCALE_TO_DISPLAY`); by default it
does, and says so only after the first frame. The scene and apps keep their units, and only
`host.zig` turns lengths into pixels. Text is measured as large as it is drawn. When the scale is
not whole, damage grows to whole pixels.

## Messages

The current wire version is 4. Swen accepts version 3 clients as well and
echoes the requested version in `Welcome`. The first eleven patch codes are
unchanged. Only a connection that requested v4 may use code 12.

### ScrollText

`protocol.scrollText(first, count, bottom)` shifts the bodies of consecutive
text siblings up by one in document order. The first body drops out, the last
becomes `bottom`, and each node keeps its id, style and geometry. Swen checks
all 2–128 siblings, their owner, and the net text limit before changing any
of them. An invalid range rejects just that op. Later ops in the same batch
see the updated rows after a successful scroll.

On the wire, write the following fields in order inside a `Batch`. All integers
are little-endian, and the length counts UTF-8 bytes.

| Field | Encoding |
| --- | --- |
| Op code | i32, 12 |
| First row | i32 id or -1 followed by the usual length-prefixed name |
| New bottom row | u32 length followed by the text |
| Row count | i32 including both endpoints |

As with `InsertChild`, the integer argument follows the text. The
operation also works when pixel copying is unavailable. Swen swaps text pool
descriptors, reuses measurements at the same font size when valid and always
remeasures the newly supplied row. For one whole page of text per frame,
optionally followed by a cursor rectangle, shifted rows with unchanged
dimensions share the page's cached damage bounds. Rows whose sizes change
still get individual layout updates.

### Message types

| From the app | |
| --- | --- |
| `Hello` | Protocol version and the app's name |
| `Open` | The app's first markup |
| `Batch` | A number, then patch ops to the end of the message, which appear together |
| `Close` | The app is leaving |

| From Swen | |
| --- | --- |
| `Welcome` | Version, screen size, limits and what is supported |
| `Rejected` | A batch number, or 0 for `Open`, and which op and why. The others still apply |
| `Shown` | The latest batch number now on the screen |
| `Event` | A node's id, the kind of event and its details |
| `CloseRequested` | The user wants the app gone |

- **Pacing.** Swen draws at most one frame for each refresh of the screen, with all that
  has arrived by then. `Shown` tells an app which batch is on the screen, so that it need
  not send more than can be seen.
- **Events are asked for.** A node lists what it wants: `events (press, move, scroll)`,
  and `keys` on the app itself. The rest is never sent. [security.md](./security.md) says
  who gets them. An event names the nearest node with an id that listens.

| Event | Details |
| --- | --- |
| Pressed, released | x, y, button, modifiers. A release elsewhere names the app itself |
| Moved | x, y; at most one for each frame |
| Left | The pointer is no longer over it |
| Scrolled | x, y, steps right, steps down |
| Key | Place on the keyboard, meaning, modifiers, and whether let go, pressed or repeated |
| Typed | Text |
| Focused | Whether the keyboard is now the app's |

A launched program may get keys before it has opened; they name an empty id.

## Memory

| What | Where it lives |
| --- | --- |
| Bytes being received or sent | Fixed buffers in `host.zig`, one pair per app |
| A batch | Nowhere: each op is applied as it is read. If the message turns out malformed, the app is dropped with all its nodes |
| Which apps are connected | A fixed table in `wire.zig` |
| An app's nodes | The scene |

The table holds app numbers and never slots, because slots change when a scene moves.

## Limits

| | For each app | For all together |
| --- | --- | --- |
| Nodes | 20,000 | 200,000 |
| Text, ids included | 4 MB | 64 MB |
| Connections | | 256 |
| One message | 1 MB | |
| Messages an app leaves unread | 1 MB | |

- An op that would pass a limit on nodes or text is rejected, and the rest of its
  batch still applies. `Welcome` tells an app its limits.
- A malformed message, or too much left unread, ends the connection.
- What a `.swen` file holds is the user's own and is not limited.

Wayland itself allows 4 KB unread. GNOME and KDE raised that to 1 MB, because apps that
stalled for a few milliseconds were cut off. Android limits its layers in total, since
leaks in apps used to bring its compositor down.

Not covered: apps that stay within the limits and are slow to draw.

## Order of work

1. **Done: keep the scene when the window is resized.**
2. **Done: connect and draw.** `Hello`, `Open`, `Batch`, `Rejected` and `Shown`. An
   app's nodes go when it leaves or dies, and stay when the desktop is loaded again
   with `r`. `src/demo.doxa` is an app that links only libc.
3. **Done: limits**, for each app and for all together. `tests/apps.py` also covers
   malformed messages, floods, thousands of connections and apps that take all they can.
4. **An app row in `-- compare`**, to count both processes. Its 10,000 boxes are 20,001
   nodes, just over what an app may have, so that size needs fewer or a higher limit.
5. **Done: input.** Presses, movement, scrolling, keyboard and focus, and a launcher
   (`src/launcher.doxa`) that needs all of it.
6. **Wayland apps as nodes**, for the comparison below.

## The three-way comparison

One real app, three ways: its Wayland version under Hyprland, the same program shown
by Swen, and a version written for Swen.

**The app is rofi**, the launcher. It is in real use, small, all text and lists, and
draws on the CPU into shared memory, so Swen can host it without the GPU.

| | Needs |
| --- | --- |
| rofi under Hyprland | Nothing |
| A launcher written for Swen | Nothing any more. [performance.md](./performance.md) compares it with rofi on X11 |
| rofi shown by Swen | Step 6: Swen as a Wayland server, with shared-memory buffers, a keyboard and the layer shell extension |

To compare: CPU per key press in the app and in the compositor, memory, start, and the
time from a key press to the screen. Hyprland draws with the GPU and Swen does not, so
their CPU figures do not measure the same work.

## Done when

| | Target |
| --- | --- |
| One word from an app, 100 boxes, both processes and the display server | under Qt's 0.71 ms |
| Change sent to change handed to the display | under 2 ms |
| Ten idle apps | no CPU measured |
| 10,000 connects and disconnects | no memory growth |
| Any malformed message | affects only its sender |

## Apps on the desktop

- **An app appears when it connects.** `.swen` files keep describing the desktop. Later
  a file could name apps to start.
- **Swen chooses its position, and the app asks for a size.** An app that could place
  itself could also cover another.

## Not in this plan

Images, clipboard, drag and drop, input methods, accessibility, apps of other users
and Wayland surfaces.
