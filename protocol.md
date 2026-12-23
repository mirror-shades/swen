# App protocol plan

How an app in its own process shows a UI through Swen. [contract.md](./contract.md)
says what the messages mean; this says how they travel, and in what order to build
it. **A draft: nothing here is built yet.**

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
| Naming nodes | The string ids patches use now | A whole patch, lookup included, takes 2-5 us |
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
- It is not tested on Wayland yet. Where SDL gives no connection to wait on, the
  thread is the fallback.

## Messages

| From the app | |
| --- | --- |
| `Hello` | Protocol version and the app's name |
| `Open` | The app's first markup |
| `Batch` | A number, then patch ops, which appear together |
| `Close` | The app is leaving |

| From Swen | |
| --- | --- |
| `Welcome` | Version, screen size, limits and what is supported |
| `Rejected` | A batch number, which op, and why. The others still apply |
| `Shown` | The latest batch number now on the screen |
| `Event` | A node's id, the kind of event and its details |
| `CloseRequested` | The user wants the app gone |

- **Pacing.** Swen applies at most one batch per app per frame. An app that sends
  faster fills its own socket and waits; `Shown` tells it when to send more.
- **Events are asked for.** A node lists what it wants, such as `events (press)`. The
  rest is never sent.

## Memory

| What | Where it lives |
| --- | --- |
| Bytes being received or sent | Fixed buffers in `host.zig`, one pair per app |
| A decoded batch | The event's block, gone at its `}` |
| Which apps are connected | A fixed table in the session's block |
| An app's nodes | The scene |

The table holds app numbers and never slots, because slots change when a scene moves.

## Limits per app

First guesses, to adjust after measuring: 32 apps, 20,000 nodes, 4 MB of text and
1 MB per message. An op over a limit is rejected. A malformed message, or an app that
stops reading until its buffer is full, ends that connection. Pointer movement is
merged rather than queued.

## Order of work

1. **Done: keep the scene when the window is resized.** It used to reload the document,
   which would have removed every app.
2. **Connect and draw.** `Hello`, `Open`, `Batch`, `Rejected`, and removing the nodes
   when an app leaves or dies. Reloading the desktop with `r` must keep connected apps.
3. **Limits and hostile input.** Random and cut-off messages, floods, and apps that
   die halfway. Memory must stay flat over thousands of connections.
4. **A demo app and measurements.** A clock and a counter that link no graphics
   library, and an app-in-its-own-process row in `-- compare`.
5. **Input.** Presses first, with `Shown`, then movement, scrolling, keyboard and
   focus.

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
