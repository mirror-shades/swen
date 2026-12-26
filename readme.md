# Swen

Swen is an experimental compositor, written in [Doxa](https://github.com/mirror-shades/doxa),
that renders native apps itself. An app describes its UI in a small markup
language and then sends changes to it. It needs no graphics runtime and no frame
loop of its own.

![Two apps over a desktop](./examples/apps.png)

> **Status:** early prototype. Apps connect over a socket, draw and get input, inside
> one window. See [plan.md](./plan.md).

## Building

Linux only. You need `doxa` on your `PATH`, `pkg-config`, and the development
files of Cairo and SDL2.

```sh
doxa run build.doxa              # builds bin/swen
doxa run build.doxa -- test      # builds and runs the tests
doxa run build.doxa -- demo      # builds bin/swen-demo, an app to run beside `swen run`
doxa run build.doxa -- launcher  # builds bin/swen-launcher, which starts programs
doxa run build.doxa -- apps      # tests connected apps; build swen, demo and launcher first
doxa run build.doxa -- bench     # builds and runs the benchmark
doxa run build.doxa -- race      # compares with Qt in detail; takes 2 minutes
doxa run build.doxa -- compare   # compares with GTK 4 and Qt 6; takes 3-5 minutes
```

`compare/launcher.py` compares the launcher with rofi.

The optional [terminal experiment](terminal/readme.md) runs a shell through
libghostty-vt and compares Swen with Ghostty on a private display.

The first build also compiles the Zig parts and can take a minute or two. After
that it takes seconds.

```sh
bin/swen run examples/apps.swen --stats   # r reloads the file, escape quits
bin/swen run examples/apps.swen --launcher bin/swen-launcher   # control+alt+space opens it
bin/swen shot examples/apps.swen out.png --size 640x420
bin/swen dump examples/apps.swen          # the scene tree with its bounds
bin/swen check examples/apps.swen
```

## How it works

```
 .swen ──markup──┐
                 ├──> Scene ──changes──> Layout ──damage──> paint ──> pixels ──> SDL
 patches ────────┘   (retained)         (retained)
```

| File | Contents |
| --- | --- |
| `src/scene.doxa` | The retained scene: nodes, tree, properties |
| `src/pool.doxa` | Text storage for the scene |
| `src/markup.doxa`, `src/scan.zig` | What `.swen` markup means; taking its text apart |
| `src/patch.doxa` | Patch ops: how an app changes its nodes |
| `src/layout.doxa` | Where everything is, hit-testing, damage |
| `src/paint.doxa` | Turns the damaged part into drawing calls |
| `src/apps.doxa` | Connected apps: their messages and their part of the scene |
| `src/input.doxa` | Who gets the keyboard and the pointer: [security.md](./security.md) |
| `src/protocol.doxa`, `src/wire.zig` | What messages say; sockets and buffers |
| `src/demo.doxa`, `src/launcher.doxa` | Apps in their own process |
| `src/main.doxa` | Command line and event loop |
| `src/host.zig` | Drawing, with Cairo for what is turned or not ASCII, and SDL. Doxa reaches C through Zig, so this file, `wire.zig` and `scan.zig` are Zig |

## Built around arenas

In Doxa every block is an arena: what it allocates is freed at its `}`, and
nothing is freed earlier. That suits a compositor, as long as each value lives in
the right block.

```
document   one loaded file        scene, layout          dropped on reload
└─ event   one turn of the loop   damage, patches        dropped every turn
```

- **What only a frame needs is computed, used and dropped.** Damage, sorted children
  and decoded text are plain values in the event's block.
- **Positions are kept, and follow the scene's list of changes.** So a change costs
  what it touches, not what the scene holds. The tests check that they equal a layout
  made from nothing after every random change.
- **What outlives a frame is only ever written in place.** Storing a string or
  struct into something long-lived would keep the old one alive too, so the scene
  holds none. Properties are scalars in arrays indexed by node, children are linked
  by index, removed nodes are recycled, and text is bytes in one pool that is
  compacted in place, a little with each text that is written.
- **Reloading is leaving a block.** The old document goes all at once.
- **So is shrinking.** An arena cannot give back part of itself. When most of a
  scene's slots or text are unused, the live nodes move to another scene, the old
  block ends, and nothing needs repainting.
- **Pass the scene with `^`.** By value, a function that also writes through another
  `^` parameter gets a copy of the whole scene.

The soak test holds the design to this: 30,000 frames that each change text, move a
node and replace children must not make the process grow. The spike test does the
same for 100,000 nodes that come and go.

To see what the compiler decided about copies and lifetimes, compile with
`--emit-memory` and run `doxa report`.

## Markup

```
root {
    system {
        app {
            id notes
            size (320, 200)
            nodes [ text { id title body "Notes" } ]
        }
    }
    desktop {
        size ($screen_width, $screen_height)
        background (50, 50, 50, 255)
    }
}
```

An id is a text or a whole number: `id 17` is found faster than `id title`, and is a
different id from `id "17"`.

| Property | On | Value |
| --- | --- | --- |
| `id` | all | a name or string, unique within its app |
| `position` | all | `(x, y)` from the parent |
| `opacity` | all | 0 to 1, for the node and its children together |
| `z` | all | order among siblings; ties keep document order |
| `visible`, `hittest` | all | `true` or `false`; an app itself is always hit |
| `events` | all | `(press, move, scroll, keys)`, any of them; `keys` counts on an app itself |
| `size` | `rect`, `container` | `(width, height)`; required on `rect` |
| `clip` | `rect`, `container` | cut children to this node; always on for apps |
| `background`, `radius` | `rect` | `(r, g, b, a)` from 0 to 255; a number |
| `matrix` | `transform` | `(a, b, c, d, e, f)` |
| `body`, `color`, `text_size` | `text` | string; `(r, g, b, a)`; a number |
| `nodes` | all but `text` | `[ children ]` |

`desktop` and `app` take what `rect` takes. `//` starts a comment.

`$screen_width` and `$screen_height` stand for the size of the window in `size`,
`position`, `radius`, `matrix` and `text_size`. They follow it when it is resized,
until a patch sets that value; the rest of the scene stays as it is.

[contract.md](./contract.md) describes the full app contract Swen is working
towards.

## License

GPLv2, see [LICENSE](./LICENSE).
