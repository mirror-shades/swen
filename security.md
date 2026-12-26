# Input and security

Who gets what the user types and clicks, and what an app can and cannot do. Built on
2026-12-23; the code is `src/input.doxa`, and `tests/apps.py` attacks each rule.

## The rule

**Only the user decides who gets input**, by pressing on an app or with a shortcut that
no app gets to see. An app cannot ask for the keyboard, is never told what is meant for
another, and gets nothing it has not asked for with `events`.

## Attacks

| An app tries to | What stops it | Test |
| --- | --- | --- |
| Read what is typed elsewhere | Keys go to the one app that has the keyboard | `spying` |
| Take the keyboard | There is no message for it. Opening, hiding, showing and changing `events` do not move it | `spying` |
| Get it when another app dies | Then nobody has it | `spying` |
| Get the rest of a password when the keyboard changes hands | A key that was down then stays with neither: no repeats, no text, no release | `spying` |
| Follow the pointer over other apps | Movement only goes to the app under it, or to the one a drag began in | `input_` |
| Catch clicks unseen, with something transparent above | An app is only there where its own `background` shows, at half opacity or more. A press elsewhere in its bounds goes to nobody | `jacking` |
| Pass clicks on to what it hides | `hittest false` does not work on an app itself | `jacking` |
| Appear, grow or vanish just before a click | Where an app's shape has changed in the last half second, a press does nothing | `jacking` |
| Pretend to have, or not to have, the keyboard | Swen draws a frame around the app that has it, outside of the app and above all others | `jacking` |
| Keep the user in | Control+alt with any key is Swen's and never reaches an app: escape takes the keyboard away, tab passes it on, q quits | `spying` |
| Fill Swen's memory by not reading | Movement and scrolling are left out for an app that is behind; with 1 MB of keys unread it is cut off | `deaf` |
| Fill Swen's memory with clips and fading groups inside each other, or crash it with odd sizes | Together they hold 8 times the canvas at most; beyond that only an edge or a fading is lost | unit test `paint` |
| Crash Swen, or stop it drawing, with text squeezed nearly flat | Text gets a Cairo surface of its own, as Cairo refuses to use one again after an error. Letters that FreeType cannot draw are filled as outlines | unit test `paint` |
| Overload Swen or others with a fast mouse | At most one movement for each frame | `input_` |
| Write to the user's terminal through an id | Swen prints nothing that comes from an app | |

## What is passed on

- **Text** is checked to be UTF-8, and control characters are taken out. Enter, tab and
  the like are keys.
- **Places** count from the app's corner, so that an app does not learn where it is.
- **Modifiers** are those at the moment of the key. SDL's own answer is about the latest
  event it has read, which let a quickly tapped shortcut reach an app as a plain key.

## A launched program

Control+alt+space starts the program given with `--launcher`. It gets one end of a socket
pair, so Swen knows for certain which connection it is, and the keyboard from the first
moment: what is typed before its window is there waits for it, and does not go to the app
from before. If it opens nothing within 5 seconds, it loses the keyboard. Swen starts it
without a shell and closes everything else it has open. A launcher in turn does not pass
its connection to what it starts.

## Not covered

- **An app that is not in a sandbox.** It runs as the user, so it can read their files,
  and more than any rule here keeps from it. A sandbox is needed for the rules to mean
  much, and Swen does not set one up yet. An app needs nothing but the socket: the test
  `sandbox` runs one in bubblewrap without files, network or a view of other processes.
- **The display server below.** As a window under X11, Swen cannot stop other X programs
  from reading the keyboard. Running on the hardware would end that.
- **Memory of Swen.** A program of the same user may be able to read it, depending on the
  system (`ptrace_scope`). `PR_SET_DUMPABLE` would prevent that, and would also keep
  the memory measurements from working, so it needs a switch.
- **A picture of another app** drawn inside an app's own bounds. The frame shows which
  app has the keyboard, not whether it is honest. Showing its name would need names that
  can be trusted, which a sandbox could vouch for.
- **All apps of the user are equal.** There are no permissions, and none are needed until
  there is something to ask for: clipboard, screenshots, pictures of other apps.

## Next

1. Start apps in a sandbox: `bwrap` with the socket pair, from a file that says what the
   app needs.
2. `PR_SET_DUMPABLE`, off when measuring.
3. Clipboard: only given to the app with the keyboard, and only right after a key.
