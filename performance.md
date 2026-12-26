# Performance

Swen should cost far less than a traditional UI toolkit. This is what that means in
numbers, and where it stands.

## Targets

| | Target | Now | |
| --- | --- | --- | --- |
| Doing nothing | no CPU at all | none measured | met |
| Changing one word, 100 boxes | no more than Qt's 0.71 ms | 0.51 ms | met |
| Changing one word, 10,000 boxes | at most twice the cost with 100 | 1.1 times | met |
| The same, before the window | under 0.1 ms | 0.012 ms | met |
| Recolouring 1,000 boxes | half of the faster toolkit | 0.54 of GTK | close |
| Memory, 1,000 boxes | under 20 MB | 16 MB | met |
| Input to screen | not set | not measured | |

Times include what the display server spends.

## Comparison

`doxa run build.doxa -- compare`, 2026-12-22, i7-7500U. The same window in each: a
grid of coloured boxes with a word in each. 500 are visible and the rest are below
the edge. CPU time in milliseconds per change, with the display server's share after
the plus. Medians of three runs.

| Boxes | | Start | Memory | Change one word | Recolour all |
| --- | --- | --- | --- | --- | --- |
| 100 | Swen | 71 | 14 MB | **0.4 + 0.1** | **2.0 + 0.4** |
| | GTK 4 | 151 | 17 MB | 2.4 + 0.8 | 13.6 + 8.4 |
| | Qt 6 | 68 | 23 MB | 0.6 + 0.1 | 4.3 + 0.5 |
| 1,000 | Swen | 120 | 16 MB | **0.4 + 0.1** | **13.0 + 2.0** |
| | GTK 4 | 261 | 20 MB | 9.9 + 0.8 | 22.4 + 5.4 |
| | Qt 6 | 98 | 30 MB | 0.8 + 0.2 | 34.5 + 1.7 |
| 10,000 | Swen | 424 | 44 MB | **0.4 + 0.2** | **41 + 2** |
| | GTK 4 | 877 | 51 MB | 73.0 + 0.7 | 144 + 5 |
| | Qt 6 | 525 | 48 MB | 2.5 + 0.2 | 5498 + 11 |

**Compare within a size, not between sizes or days.** The processor changes speed as
it runs, and the same figure can be two to three times higher in another run. The
order of the three stayed the same for changing one word.

## What it says

- **Swen has the cheapest small and big changes at every size here.** The recolouring
  figures for Qt are too high in big scenes: each label asks for its own repaint. The
  race below gives it the fastest way, and there Swen is 7-35% cheaper.
- **Keeping positions mattered most in big scenes.** Following one changed word among
  10,000 boxes takes about 3 us. Laying everything out took 18,264 us. The kept
  positions cost about 7 MB with 10,000 boxes.
- **Chunks took the size of the scene out of small changes.** A list of more than 64
  children is kept in chunks with their own bounds. Painting one word among 10,000
  boxes took 180 us when every box was checked, and takes 8 us now.
- **What is left is drawing itself**, which is what strips are for.
- **Sending only the changed part mattered.** Swen used to copy the whole window for
  every change: one word among 100 boxes cost 3.4 + 2.2 ms, against 0.7 + 0.3 for Qt
  in the same run.

## On the real desktop, 2026-12-23

Under Hyprland 0.57 on a 3840x2160 screen at scale 2. Each program had one window of 1280x720
units with 500 boxes on an empty workspace. CPU ms per change: the program (Swen and the app
together), then Hyprland, without what it uses anyway. Two runs each, within 8% of each other
in all but one case.

**An earlier table here was wrong.** SDL counts a window in pixels on this screen, so Swen drew
2560x1440 through SDL and 1280x720 through shared memory, and the two were compared as equals.
Memory left out what is shared with Hyprland. Here the pixels were checked for Swen, Qt draws
for the screen's scale by itself, and shared memory is counted.

At the screen's full resolution, 2560x1440 pixels. **The processor was held at 1.1 GHz to save
power, so compare within the table only;** at full speed all of it is several times faster.

| Change | Swen | with shared memory only | through SDL | Qt Widgets |
| --- | --- | --- | --- | --- |
| One word, 60 a second | **1.1 + 2.0** | 1.0 + 2.4 | 2.4 + 2.5 | 1.0 + 2.5 |
| Scrolled | **11 + 2** | 21 + 13 | 22 + 3 | 51 + 7 |
| Every color | **12 + 2** | 20 + 13 | 22 + 3 | 38 + 8 |
| GPU ms, one word | **0.2** | 0.4 | 8.1 | 1.2 |
| GPU ms, scrolled | **5** | 13 | 12 | 18 |
| Memory, MB, with the app | **43** | 57 | 51, and more on the GPU | 54 |

- **For one word** Swen takes 10% less than Qt, and a third less than through SDL.
- **For large changes** it takes a third to a quarter of what Qt does. The GPU reads the picture
  where Swen drew it ([how](./protocol.md)). With shared memory only, Hyprland copies 14 MB for
  each frame, and for Qt it does so too.
- The column through SDL is from an earlier run that day.

With 1280x720 pixels for both (`QT_SCALE_FACTOR=0.5`), at full speed, the same day:

| Change | Swen | Qt Widgets |
| --- | --- | --- |
| One word, 60 a second | 0.3 + 0.8 | 0.3 + 0.7 |
| Scrolled | **1.7 + 1.4** | 11.7 + 2.2 |
| Every color | **2.0 + 1.6** | 8.9 + 2.4 |

The launcher with 3,000 names, medians of 7 starts, without key presses. Swen on Wayland
still drew through SDL here:

| | In Swen, Wayland | In Swen, XWayland | rofi |
| --- | --- | --- | --- |
| Until it is shown | 21 ms | 20 ms | 113 ms |
| CPU, the program's and the display's | 12 + 1 ms | 8 + 2 ms | 149 + 133 ms |

It is not the same work: how many pixels each drew was not checked, and rofi opens a surface
of its own that Hyprland animates, while Swen's window is already open. rofi's time is until
Hyprland reports the surface, and Swen's until its last frame is handed over.

## After drawing without Cairo, 2026-12-23

CPU ms per change with 500 boxes, the X server's included, after steps 1 and 2 of
[efficiency.md](./efficiency.md). *Before* is after step 1. The four took turns on a quiet
machine; medians of two to four runs, where runs beside other work were left out. So
**compare within a row, not with the tables below.**

| Change | Before | Swen | as an app | Qt Widgets |
| --- | --- | --- | --- | --- |
| One word | 0.06 | **0.04** | 0.06 | 0.05 |
| One box dragged | 0.05 | **0.03** | 0.06 | 0.08 |
| Scrolled | 3.7 | **1.8** | 1.9 | 10.5 |
| 20 boxes replaced | 0.50 | **0.24** | 0.28 | 1.8 |
| Every visible word | 4.0 | **2.3** | 2.4 | 6.7 |
| Every color | 4.0 | **2.3** | **2.3** | 9.0 |
| Every color, rounded | 8.2 | 3.5 | **2.4** | 9.4 |
| Every color, half transparent | 4.8 | **2.5** | **2.5** | 7.5 |
| Pile of large see-through boxes | **10.9** | **10.9** | **10.9** | 18.4 |
| 20 boxes far apart change color | 0.31 | **0.17** | 0.32 | 0.50 |
| Every word, under something opaque | 0.98 | 0.61 | 0.67 | **0.13** |
| Everything hidden, and shown again | 4.9 | 2.5 | **2.4** | 11.5 |
| Everything fades | 7.1 | **4.9** | 5.4 | 11.2 |
| 40 lines of 140 letters move up | 5.1 | **3.1** | 3.2 | 5.1 |
| Memory, MB | 15.3 | 12.8 | 17 | 29 |

With 5,000 boxes, scrolling went from 7.2 to 3.9 ms (Qt Widgets 16.7), every color from 6.5 to
4.8 (9.0) and rounded from 10.0 to 4.0 (12.4).

Step 3, reading markup without making strings, brought the replaced boxes from 0.44 to 0.24 and
the start with 5,000 boxes from 143 to 59 ms, where Qt Widgets takes 100 to 127. With 500 it
went from 50 to 42, about level with Qt Widgets.

**Qt Widgets is still ahead** in changes under something opaque.

## Swen and Qt, 2026-12-23

`compare/race.py` on a quiet machine (3-8% busy). CPU time in milliseconds per change, the
X server's included; medians of five runs. *As an app* is an app in its own process, with
both processes counted. The cheapest is bold. All four programs were checked to show the
same picture in every case.

### Nine common changes

| Change | 500: Swen | as an app | Widgets | Quick | 5,000: Swen | as an app | Widgets | Quick |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| One word | **0.04** | 0.07 | **0.04** | 1.0 | **0.04** | 0.07 | 0.17 | 48.4 |
| One box dragged | **0.05** | 0.08 | 0.08 | 0.64 | **0.05** | 0.08 | 0.30 | 49.9 |
| Scrolled | **4.8** | 5.0 | 10.6 | 16.5 | **6.4** | 6.5 | 13.1 | 109 |
| 20 boxes replaced | **0.53** | 0.59 | 1.6 | 2.2 | **0.55** | 0.57 | 10.6 | 47.6 |
| Every visible word | **5.3** | 6.1 | 6.7 | 12.7 | **5.5** | 5.7 | 7.3 | 65.2 |
| Every color | **4.6** | 5.0 | 6.8 | 9.4 | **5.2** | 5.5 | 7.9 | 82.7 |
| Every color, rounded | **8.6** | 9.1 | 9.7 | 14.1 | **9.2** | 9.5 | 11.0 | 52.3 |
| Every color, half transparent | **4.9** | 5.3 | 7.2 | 11.4 | **5.7** | 5.8 | 8.8 | 25.4 |
| Pile of large see-through boxes | **10.9** | 12.1 | 15.0 | 11.9 | 11.1 | **11.0** | 16.7 | 14.5 |
| Start | 45 | 53 | 42 | 86 | 134 | 140 | 89 | 417 |
| Memory, MB | 15 | 19 | 28 | 41 | 23 | 27 | 33 | 77 |

An app may have 20,000 nodes, so with 50,000 boxes Swen can only be raced by itself. Qt Quick
did not finish in 50 seconds the day before. Medians of two runs:

| 50,000 boxes | Swen | Widgets |
| --- | --- | --- |
| One word | **0.05** | 2.9 |
| One box dragged | **0.06** | 3.5 |
| Scrolled | **16.0** | 22.3 |
| 20 boxes replaced | **0.57** | 83.5 |
| Every visible word | **5.3** | 10.1 |
| Every color | **11.5** | 13.2 |
| Every color, rounded | **15.3** | 16.5 |
| Every color, half transparent | **11.6** | 13.9 |
| Pile of large see-through boxes | **10.8** | 20.6 |
| Start | 1,066 | 2,625 |
| Memory, MB | 70 | 75 |

**Swen by itself is the cheapest in all of them,** level with Qt Widgets for one word among
500 boxes. The closest after that are the pile against Qt Quick, 8% cheaper, and rounded
boxes against Qt Widgets, 11% cheaper with 500 and 7% with 50,000.

### Eight more

`--cases=more`; medians of three runs, five for the lines of text, and two for the last three
rows.

| Change | 500: Swen | as an app | Widgets | Quick | 5,000: Swen | as an app | Widgets |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 20 boxes far apart change color | 3.9 | 4.0 | **0.33** | 1.2 | 3.9 | 4.1 | **2.0** |
| Every word, under something opaque | 5.5 | 5.6 | **0.09** | 5.4 | 5.6 | 5.8 | **0.10** |
| 40 lines of 140 letters move up | 4.5 | 4.8 | **4.1** | 5.2 | | | |
| Everything hidden, and shown again | **3.6** | **3.6** | 9.1 | 7.1 | **4.5** | **4.5** | 78.8 |
| Everything fades | **6.3** | 6.5 | 8.2 | 13.7 | **7.6** | 7.8 | 86.9 |
| One word, 60 times a second | **0.18** | 0.27 | 0.26 | 1.4 | | | |
| Dragged, 1,000 steps a second | **0.10** | 0.13 | 0.16 | 0.14 | | | |
| Nothing, for a second | **0.37** | 0.46 | 0.39 | 0.49 | | | |

### Ten apps at once

`compare/together.py`: ten apps of 500 boxes, each as large as the window. One Swen serves
them all, while every Qt program brings its own copy of everything.

| | Swen | Qt Widgets |
| --- | --- | --- |
| Memory | **55 MB** | 159 MB |
| CPU time to start them | **212 ms** | 439 ms |
| A word in each, 60 times a second | **82 ms a second** | 122 ms a second |
| Nothing | under 1 ms a second | under 1 ms a second |

### Where Qt wins

*From before steps 1 and 2 of [efficiency.md](./efficiency.md). Swen is ahead in the first
and third [since](#after-drawing-without-cairo-2026-12-23), and the second went from 5.5 to
0.61 ms.*

- **Changes far apart.** Swen keeps at most 8 damaged rectangles. After that they merge into
  ones that cover the window, and everything is drawn. With the trials of
  [efficiency.md](./efficiency.md) it takes 0.14 ms, less than half of what Qt does.
- **Changes under something opaque.** Qt paints nothing. Swen draws it all, and the cover on
  top. The plan has a step for it, which is not tried yet and will not be enough by itself.
- **Long lines of text,** by a little. The letters take Cairo about 1.4 of the 4.5 ms. But
  Swen fills the window three times, of which one is seen, and then copies it. With the
  trials it takes 3.4 ms, less than Qt.
- **The start** with up to 5,000 boxes. With the trials it is 35 ms with 500 and 73 with
  5,000, less than Qt.
- **One word from an app in its own process,** when changes follow each other without a pause.
  At 60 a second it is level.

### Without a pause

While an app replaced 20 boxes 45,833 times in 40 seconds, Swen's own process went from 9,316
to 9,348 KB in the first 4 seconds and then stayed there. The slowest 1% of large changes
take up to 2.4 times the median in Swen, and 1.7 times in both Qt programs.

### What was wrong before

In "every word" and "every color", Qt Widgets did not repaint its boxes until this run. To
spare it 500 repaints the race asked for one of the whole grid, and there Qt leaves out
children that say they are opaque. It painted the gaps between them, which took it longer
than the boxes do. Its figures were 12-47% too high, so Swen's lead with 500 boxes was given
as 41% and 49% and is 21% and 32%. The boxes no longer say that they are opaque in these
cases. That is the fastest way that is right: if every box repaints itself, a change of
5,000 takes Qt 47-175 ms.

`compare/race.py --check` compares the pictures, and would have shown it.

## Swen and Qt in detail

*These figures are from before the work described at the end of this section. Those for Qt
Widgets in "every word" and "every colour" are too high, as explained
[above](#what-was-wrong-before).*

`doxa run build.doxa -- race`, 2026-12-22, same machine. Each change follows the last
as fast as it can. CPU time in milliseconds per change, the X server's included, as
medians of three runs. *Swen app* is an app in its own process, with both processes
counted. Qt Widgets has a self-painting widget for every box, and Qt Quick a
`Rectangle` with a `Text`, on its software renderer.

500 boxes, all visible, as a well-made app would have:

| Change | Swen | Swen app | Qt Widgets | Qt Quick |
| --- | --- | --- | --- | --- |
| One word | 0.08 | 0.21 | 0.11 | 2.2 |
| One box dragged over the others | 0.13 | 0.23 | 0.29 | 1.5 |
| Everything scrolled by 3 pixels | 14 | 9 | 23 | 31 |
| 20 boxes replaced | 1.4 | 1.5 | 3.6 | 3.9 |
| Every word | 13 | 19 | 24 | 32 |
| Every colour | 13 | 15 | 19 | 18 |
| Every colour, rounded boxes | 18 | 22 | 20 | 27 |
| Every colour, half transparent | 16 | 14 | 17 | 25 |
| 100 large see-through boxes in a pile | 31 | 25 | 40 | 36 |
| Memory | 15 MB | 19 MB | 28 MB | 39 MB |

**Runs differ by up to half, and a repeat put Widgets ahead in four of the large
changes.** So those were measured again, 16 times, Swen and Widgets in turn:

| Change | Swen's cost against Widgets | Likely range | Swen cheaper in |
| --- | --- | --- | --- |
| Every word | 0.65 | 0.60-0.76 | 15 of 16 |
| Every colour | 0.61 | 0.57-0.68 | 16 of 16 |
| Scrolled | 0.84 | 0.67-0.95 | 14 of 16 |
| Half transparent | 0.83 | 0.72-0.98 | 12 of 16 |
| **Rounded** | 0.98 | 0.81-1.10 | 8 of 16: **a tie** |

The first two rows are void, as Qt Widgets did not repaint its boxes there. Where the app
looks cheaper than Swen alone, that is noise too.

5,000 boxes, 4,500 of them out of sight:

| Change | Swen | Swen app | Qt Widgets | Qt Quick |
| --- | --- | --- | --- | --- |
| One word | 0.11 | 0.18 | 0.44 | 91 |
| One box dragged | 0.11 | 0.25 | 0.81 | 92 |
| Scrolled | 15 | 17 | 36 | 226 |
| 20 replaced | 1.1 | 1.6 | 26 | 111 |
| Every visible word | 14 | 14 | 25 | 121 |
| **Every colour** | 32 | 36 | **22** | 150 |
| **Every colour, rounded** | 39 | 44 | **23** | 119 |
| **Every colour, half transparent** | 29 | 41 | **20** | 57 |
| Memory | 30 MB | 32 MB | 33 MB | 75 MB |

50,000 boxes, one run: one word 0.10 in Swen and 6.9 in Widgets; 20 replaced 1.6 and
191; every colour **205 and 41**; memory **155 MB and 74 MB**. Qt Quick did not finish in
50 seconds.

For 15 seconds without a pause, 10,552 replacements of 20 boxes took Swen from 14.6 to
14.8 MB, and 143,315 changed words from 14.6 to 15.7 MB.

- **Swen lost when very many nodes changed at once.** Finding each by its id, setting
  it and following the change takes 2 to 3 us a box, seen or not; drawing does not grow.
  See below for what numbers in place of text ids changed.
- **The slowest 1% of large changes take about twice the median**, in all four.
- **Qt Quick is at a disadvantage.** It is made for the GPU, and an app with thousands
  of rows would use a list view that makes only the visible ones.

### Numbers for ids

The tables above are from before a node's id could be a number (`id 17`). The race uses
numbers for Swen since. Old and new in turn, three rounds: every colour of 50,000 boxes
went from 155 to 120 ms (0.77 to 0.87 of the old cost), which is still about three times
that of Widgets. With 5,000 boxes or fewer the difference is within the noise.

Finding a node went from 0.3-0.4 us to 0.02. As much again went on `each p in batch`,
which copies every patch; `apply` now goes by index. What is left for a box is mostly
building its patch (0.7 us) and following the change in the layout (0.4 us).

### Colors without layout

A new color moves nothing, so the layout now only marks the box it has kept. Processor
instructions for each recolored box, which do not depend on what else is running:

| Stage | Before | After |
| --- | --- | --- |
| Building the patch | 4,700 | 4,700 |
| Applying it | 2,100 | 2,100 |
| Layout | 3,600-3,800 | 260-350 |

That is a third of the work before painting. The layout took 0.53 us a box and takes
0.02-0.03.

### Changes written straight into the message

An app writes each op into the message, and Swen applies it as it reads it, with no
batch in memory at either end. Instructions per op, for 5,000 at once, from making it to
its being in the scene:

| Change | As patches | In the message |
| --- | --- | --- |
| Color | 6,600 | 1,700 |
| Word | 13,600 | 8,200 |

Most of the old cost was copying the patch, a struct with three texts and an array, each
time a function returned it. "As patches" is without a message, so an app paid more.
The race makes its changes this way now, also where Swen draws by itself.

### Colors by number

Nearly half of a recoloring then went on handling each op as if it could be any: nine values
passed along, and an empty list made for the numbers a color does not have. Colors of
numbered nodes now have a way of their own, with the same rules. Recoloring 50,000 boxes went
from 93.9 to 66.6 million instructions.

## Why Qt is quick

Measured by counting and sampling what Qt runs for one changed word.

- It keeps every widget's place until something moves it.
- A changed widget puts itself on a list, so nothing has to be searched for it.
- It paints one widget, 1,440 pixels, and sends that rectangle.
- A group outside the changed area is ruled out with one check.

It does not escape long flat lists: with 10,000 boxes in one, 80% of its time goes on
checking the changed label against its siblings. In groups of 100 the same change was
about 28 times cheaper.

## What it leaves out

- **The GPU.** All three drew on the CPU, off screen. On a real desktop GTK usually
  uses the GPU. SDL may also show Swen's picture with it, and then puts the whole
  window together again for each change.
- **Messages,** in the comparison with GTK. Swen's changes come from inside the process
  there, which flatters it. The race has it both ways.
- **Sharing.** One Swen would serve every app, where each toolkit app pays for its
  own start and memory. That should help Swen, and is not shown here.
- **Virtual lists.** Real GTK and Qt apps avoid making 10,000 widgets. That size
  shows how cost grows, not how a well-made app behaves.
- Delay from input to screen, power, and large screens.

## A launcher, against rofi

`compare/launcher.py`: Swen with its launcher, and rofi 2.1.2 (`-x11 -show run`), off screen
on one X server, with the same names in `PATH`, 15 rows, a window as wide and the same
font. Medians on a quiet machine. CPU counts everyone involved: the X server, and for Swen
both Swen and the launcher.

| | Swen, 3,000 names | rofi | Swen, 30,000 names | rofi |
| --- | --- | --- | --- | --- |
| From the shortcut to the list | 21 ms | 51 ms | 72 ms | 82 ms |
| CPU for that | 9 ms | 43 ms | 58 ms | 71 ms |
| A typed letter, until it shows | 1.0 ms | 2.6 ms | 1.6 ms | 5.8 ms |
| CPU for that | 0.8 ms | 3.6 ms | 1.3 ms | 13.3 ms |
| One row down | 1.2 ms | 1.8 ms | 1.2 ms | 1.9 ms |
| CPU for that | 0.8 ms | 1.5 ms | 0.8 ms | 1.6 ms |
| Memory of the launcher | 4.6 MB | 7.2 MB | 6.3 MB | 12.9 MB |

What to keep in mind:

- **Rofi does more.** It has themes, icons, history and sorting, shapes its text, and
  its default look has a scroll bar and striped rows.
- **Swen itself takes 12 MB on top**, which is there anyway for all apps. For rofi that is
  the X server, which is not counted.
- **The start is not quite the same work.** rofi was started by the test itself, and Swen
  starts its launcher when it sees the shortcut.
- **This is X11.** [Above](#on-the-real-desktop-2026-12-23) is the start under Hyprland. Rofi
  shown by Swen is still to come (protocol.md).

## Terminal experiment

The first comparison below predates [pixel reuse for scrolling](#reusing-scrolled-lines).
The latest is [further down](#against-ghostty-again-2026-12-25), with the
[footprint](#footprint) of both.

[Run the client and comparison](terminal/readme.md). The same program running
on a PTY writes plain ASCII to Ghostty 1.4.0-arch2 or to a Swen client using
libghostty-vt 1.1.0. Both show 80 columns and 24 rows in Liberation Mono at
720×408 pixels, with the cursor hidden. Swen retains one text node per row.
Its client uses the library's dirty rows to choose which lines to read.

`python3 compare/terminal.py --wayland`, Intel i7-7500U with integrated graphics,
private headless Sway 1.12, GLES2, direct scanout disabled. Each cell below
reports milliseconds per requested update, including Sway. CPU results show
the median and range of three rounds. GPU results show the median DRM render
engine time. The two clocks can overlap.

| PTY output | Swen CPU | Ghostty CPU | Swen GPU | Ghostty GPU |
| --- | ---: | ---: | ---: | ---: |
| Change six characters | 2.12 (1.93–2.12) | 4.22 (3.94–4.64) | 0.047 | 1.190 |
| Scroll up one line | 5.46 (5.26–6.32) | 4.94 (4.54–5.43) | 0.207 | 1.220 |
| Rewrite the 24 rows | 4.84 (4.49–5.40) | 5.54 (4.73–6.11) | 0.214 | 1.261 |

Private memory after the workloads was **12.0 MiB** for the Swen window and
client together and **58.2 MiB** for Ghostty. This sums private clean and dirty
pages, excluding Sway, the writer and shared pages. It does not measure all
graphics allocations.

Each round has 60 updates per workload, spaced about 50 ms apart after warmup.
The order of the terminals alternates. Screenshots check row changes before
each workload, outside the timed interval. The benchmark counts requests,
without a presentation fence per frame. It measures resource use at this pace,
leaving latency, missed frames and sustained throughput open. The writer's CPU
is excluded. In Swen all measured render-engine time was in Sway.

The six-character change consistently took about half the CPU in Swen. Scroll
and full-page CPU ranges overlap, and the order changed in shorter trials.
Both made Swen repaint almost the whole window in this run. The Swen
prototype currently omits styled text, Unicode rendering and many of
Ghostty's interactive features.

### Reusing scrolled lines

Before ScrollText, we compared the same one-line scroll with copying enabled,
with `--no-scroll-copy`, and in Ghostty. The order rotated over three rounds of 60 requests per program. Each request adds a line at the
bottom of the 80×24 terminal, about 50 ms apart. Same Intel GPU, private Sway
and font as above. The cursor is hidden.

| Mode | Terminal CPU | CPU including Sway (range) | GPU including Sway | Private memory |
| --- | ---: | ---: | ---: | ---: |
| Swen copying | 2.27 ms | 3.24 ms (2.82–3.32) | 0.218 ms | 12.4 MiB |
| Swen repainting | 4.49 ms | 5.55 ms (5.02–5.56) | 0.208 ms | 12.4 MiB |
| Ghostty | 4.42 ms | 5.38 ms (4.46–5.45) | 1.173 ms | 57.9 MiB |

The combined CPU median fell **42%** with copying and was **40%** below
Ghostty's. Swen's own GPU cost remained zero on the render engine. Sway still
had to display the whole changed surface. The test measures work per request.
Latency and peak frame rates remain unmeasured. Each column takes its median
independently. The terminal column includes both Swen processes.

After timing, each run captured the screen, cleared it and drew the expected
rows from scratch. All nine comparisons matched every RGB byte. A separate
`--verbose` run showed 11 copies in 11 scrolls and zero with copying disabled.

Swen checks for an exact match between the new lines and the previous lines
one row down, including font, color and background. It copies 23 rows directly
from the previous canvas or Wayland buffer, then paints the newly exposed row.
If the previous bottom row contained the cursor, it repaints the last two rows
to avoid carrying the cursor upward.

This path applies to opaque, full-window, evenly spaced ASCII text (at first only at
scale 1, now [at others too](#scrolling-at-scale-2)),
with at most 128 rows and 256 bytes per row. Sparse edits skip the scan and
invalidate the saved rows. Unsupported layouts, overlapping content, glyphs
that extend outside their rows and larger scroll steps use ordinary damage
painting. In this first comparison the app sent each changed row separately.

### Sending one row

Run `python3 compare/terminal.py --scroll-compare --rounds 4` for the four-way
comparison. Each mode ran once in each position, with 60 timed one-line scrolls
per round on the same 80×24 Wayland setup above. The cursor was hidden and
updates came about 50 ms apart. The three Swen modes used the same binaries.

| Mode | Terminal CPU | CPU including Sway (range) | GPU including Sway | Private memory |
| --- | ---: | ---: | ---: | ---: |
| Swen, ScrollText and pixel copy | 1.881 ms | **2.795 ms** (2.737–2.862) | 0.218 ms | 12.0 MiB |
| Swen, SetText and pixel copy | 2.313 ms | 3.264 ms (3.166–3.408) | 0.218 ms | 12.1 MiB |
| Swen, SetText and repaint | 4.629 ms | 5.652 ms (5.082–6.337) | 0.211 ms | 12.0 MiB |
| Ghostty | 3.909 ms | 4.807 ms (3.966–5.366) | 1.146 ms | 57.9 MiB |

With pixel copying already enabled, ScrollText reduced combined CPU per
request by **14%** and left GPU time unchanged. Combined CPU was **42%**
below Ghostty's for this workload. These are medians of work per request.
They do not measure input latency or maximum throughput. All 16 final
screens matched a fresh rendering of the expected rows byte for byte.

For a 75-character ASCII line, `python3 tests/terminal.py` measured **103 bytes**
per scroll batch over a mock connection, down from **2,100 bytes** for 24
SetText operations. Swen rotates the stored text and reuses valid measurements
while this build still visited each affected row in layout. The terminal falls back to
SetText when the previous rows do not match the shift exactly.

### Laying out one row

For a full page of fixed-width lines, ScrollText now queues only the bottom
row for layout. Swen uses the previous bounds of the page's children for
damage. If a shifted row changes size or needs measuring, Swen queues it too.
The optimization applies to one page per frame, with an optional trailing
cursor rectangle. The scene still shifts the text descriptors and the renderer
still checks each row before copying pixels.

We saved the previous ScrollText build and ran
`python3 compare/terminal.py --layout-compare bin/swen-before-layout --rounds 6`.
Each mode appeared twice in each position. Each round requested 60 one-line
scrolls per mode on the same 80×24 Wayland setup. All 18 final screens
matched fresh renders byte for byte.

| Mode | Terminal CPU | CPU including Sway (range) | GPU including Sway | Private memory |
| --- | ---: | ---: | ---: | ---: |
| Swen, bottom row | 1.915 ms | 2.847 ms (2.532–2.918) | 0.231 ms | 12.4 MiB |
| Swen, all rows | 1.952 ms | 2.906 ms (2.480–2.999) | 0.226 ms | 12.4 MiB |
| Ghostty | 4.051 ms | 4.954 ms (4.413–5.099) | 1.227 ms | 58.0 MiB |

Swen used **43% less CPU** and **81% less GPU render time** per request than
Ghostty here. The new build's median combined CPU was 2% below the previous
build's. It won four of six rounds, with enough variation to leave the size
of any end-to-end improvement uncertain.

The isolated layout test in `doxa run build.doxa -- bench` alternates two
update queues on the same 24 premeasured rows, with 301 samples each. Median
`Layout.update` time fell from **3.602 µs to 0.338 µs**. That saves about
3.3 µs per update in isolation, a small part of the full frame. This timing
excludes constructing the queue, measuring text, painting and presenting.

### Sliding the page

Copying 23 rows was most of what a scroll still cost. Every page now has room for
128 more lines, up to 512 KB. When the display has given a page back, Swen moves the
start of the canvas down in it, and the rows that stay need no copy. At the end of the
room it goes back to the start and copies once.

- **Read in place by the GPU** (`udmabuf`): Sway holds the newest page until the next
  commit, so the page from two frames ago slides by two rows and gets one row from the
  newest. Buffers at the new places are asked for without waiting and kept. Until one is
  there, the rows are copied as before.
- **Copied by the server** (`wl_shm`): Sway gives the page back at once, and it slides by
  one row with no copy at all.

`python3 compare/terminal.py --profile-scroll BINARY`, 60 scrolls after 5 to warm up,
with `udmabuf`:

| Median per scroll | Before | Sliding |
| --- | ---: | ---: |
| Bytes copied | 1,126,080 | 52,224 |
| Setup and copy | 299 µs | 53 µs |
| Whole frame in Swen | 418 µs | 225 µs |

In total 23.8 MB were copied in place of 67.6, since some scrolls still copy everything.
The new count includes the padding at the end of each line.

`python3 compare/terminal.py --pixel-compare bin/swen-before-pixels --rounds 3`:

| Mode | Terminal CPU | CPU including Sway (range) | GPU including Sway | Private memory |
| --- | ---: | ---: | ---: | ---: |
| Swen, sliding | 1.237 ms | 2.040 ms (1.238–2.264) | 0.254 ms | 12.9 MiB |
| Swen, copying | 1.681 ms | 2.516 ms (1.524–2.539) | 0.242 ms | 11.9 MiB |
| Ghostty | 3.389 ms | 4.072 ms (2.133–4.926) | 1.635 ms | 56.3 MiB |

Sliding won all three rounds. Its median combined CPU was **19%** below copying, for
1 MiB more memory. Other programs were compiling on this machine at times, hence the wide
ranges.

`python3 tests/frames.py` compares 70 frames of scrolls, edits and a cursor that comes and
goes with full repaints, for both kinds of page and at scales 1 and 2. Every pixel is the
same. It also fails if the pages do not slide.

### Scrolling at scale 2

Lines are now reused at every scale where one is a whole number of pixels high. A line of 17
units has 34 pixels at scale 2. At 1.25 it would have 21.25, and all is painted as before.
A page has room for more lines at a larger scale, so that it slides as often.

`python3 compare/terminal.py --scale 2 --pixel-compare bin/swen-before-scale --rounds 3`,
the same window at 1440×816 pixels:

| Mode | Terminal CPU | CPU including Sway (range) | GPU including Sway | Private memory |
| --- | ---: | ---: | ---: | ---: |
| Swen, sliding | 2.406 ms | 3.391 ms (3.185–3.468) | 0.824 ms | 21.1 MiB |
| Swen, repainting | 7.540 ms | 8.432 ms (8.410–8.656) | 0.772 ms | 18.8 MiB |
| Ghostty | 4.567 ms | 5.532 ms (5.435–5.606) | 5.008 ms | 56.6 MiB |

This is **60%** less CPU than before, for 2.3 MiB more memory. Before, Swen needed more CPU
than Ghostty here, and now it needs 39% less. All of it is on the private Sway. Hyprland has
not been measured.

### Sending only what can be seen

The terminal client used to render and send a batch after every read, though Swen draws at
most one frame per refresh. Now it has one batch on its way at a time and waits for `Shown`.
It also decodes only the cells that changed, and takes the text of a scrolled row from the
row below.

CPU for a whole run, client and Swen together, private Sway at scale 1, medians of three
rounds in alternating order (2026-12-25). The flood is 200,000 lines written without a
pause. The others write 600 updates, a millisecond apart:

| PTY output | Before | After |
| --- | ---: | ---: |
| Flood | 520 ms | 144 ms |
| Scroll up one line | 314 ms | 204 ms |
| Rewrite the 24 rows | 355 ms | 258 ms |
| Change seven characters | 224 ms | 108 ms |

- With a stand-in for Swen that answers 60 times a second, the flood took about 2,500 batches
  before and 7 after.
- Without the pacing, a scroll costs the client 22,000 instructions instead of 94,000.
- An update that comes alone, 50 ms after the last, costs and takes as long as before.
- Output that comes while a batch is on its way can be seen up to one frame later than before.

### Scrolling by several lines

Output often moves the page by more than one line between two frames, and then Swen painted
all of it. Now it looks for the smallest shift by which every old line fits, copies what stays
and paints the new lines. It does so only if that paints fewer lines than changed. No new
message is needed: the app sends its changed rows as before.

Letters were the largest part of painting a page. The coverage of their pixels is now kept
once for each channel, which takes four times the memory within the same 2 MB, and blending
needs no spreading any more.

Instructions of Swen outside the kernel, thousands per frame, private Sway at scale 1, about
50 frames of 24 rows with 70 characters each (2026-12-25):

| Frame | Before | Now | |
| --- | ---: | ---: | ---: |
| Up by 1 line | 614 | 549 | -11% |
| Up by 3 lines | 4,613 | 1,759 | -62% |
| Up by 8 lines | 4,655 | 2,204 | -53% |
| A new page | 4,683 | 3,411 | -27% |

Only a scroll by one line slides the page. The others copy the lines that stay, which is about
a third of what a scroll by 3 lines still costs. `python3 tests/frames.py` compares both kinds
of scroll with full repaints.

### Doxa copies slices in bulk

Swen takes a slice of its text pool whenever it reads a node's text, and Doxa copied that one
byte at a time. With the bulk copy that became Doxa `b511c3f1`, the same Swen needs, in
thousand instructions per frame, measured as above:

| Frame | Before | Now | |
| --- | ---: | ---: | ---: |
| Up by 1 line | 547 | 383 | -30% |
| Up by 3 lines | 1,727 | 965 | -44% |
| Up by 8 lines | 2,209 | 1,392 | -37% |
| A new page | 3,390 | 2,483 | -27% |

### Against Ghostty again (2026-12-25)

With all of the above, against Ghostty 1.4.0-arch2. Same machine and private Sway, 80×24
characters. Milliseconds of CPU per update for the terminal alone, which is Swen and its
client together: medians of three rounds in alternating order, and their range. Each round
has 30 updates about 50 ms apart. The flood is 200,000 lines, once per round, in total.

| Scale 1 | Swen | Ghostty |
| --- | ---: | ---: |
| Change a word | 0.97 (0.95–1.01) | 3.53 (3.35–3.70) |
| Up by 1 line | 1.36 (1.36–1.66) | 4.21 (3.84–4.39) |
| Up by 3 lines | 1.99 (1.99–2.16) | 4.06 (4.04–4.58) |
| Up by 8 lines | 2.22 (2.18–2.33) | 4.66 (4.27–4.69) |
| A new page | 2.66 (2.54–2.78) | 4.79 (4.55–5.16) |
| Flood | 92 (87–110) | 261 (224–269) |

| Scale 2 | Swen | Ghostty |
| --- | ---: | ---: |
| Change a word | 1.10 (1.06–1.13) | 3.75 (3.09–3.81) |
| Up by 1 line | 2.59 (2.35–2.63) | 4.54 (4.29–4.56) |
| Up by 3 lines | 4.03 (3.71–4.12) | 4.59 (4.25–4.86) |
| Up by 8 lines | 4.54 (4.31–4.69) | 4.62 (4.60–4.87) |
| A new page | 5.63 (5.43–5.95) | 5.18 (4.75–6.05) |
| Flood | 70 (64–84) | 290 (277–329) |

- **At scale 2 the last two before the flood are ties:** the ranges overlap. There are four
  times the pixels to paint, and a scroll by several lines copies all that stay.
- **GPU:** Swen uses none. Ghostty takes about 1.5 ms per update at scale 1 and 4 at scale 2.
- **Sway** adds 0.8 to 1.0 ms of CPU per update to either.
- **The flood was taken in** after 86 ms by Swen's client and 161 by Ghostty at scale 1, 57 and
  191 at scale 2. That is when the writer was done, not when the end was on the screen.
- **Ghostty does more:** color, styles, Unicode, resizing and scrollback one can look at. This
  client shows plain ASCII of one size.

`python3 compare/terminal.py --wayland --rounds 3 --frames 30` gave much the same for one word
(0.97 and 3.30 ms), one line (1.45 and 4.47) and a page (3.03 and 4.47) at scale 1. The tables
came from a script of its own. The same command now has all their cases, with slightly other
text, and `--scale 2`; a short run of it at scale 1 agreed. Latency and Hyprland have not been
measured.

### Footprint

One window each, on the private Sway, one run each (2026-12-25). In MiB, Swen and its client
together. `python3 compare/terminal.py --footprint --rounds 1`, also with `--scale 2`, measures
the same. At scale 2 it came within 4 MiB of the private memory and PSS below, and found 79 MiB
on the GPU:

| Memory | Swen, scale 1 | Ghostty, scale 1 | Swen, scale 2 | Ghostty, scale 2 |
| --- | ---: | ---: | ---: | ---: |
| Private, idle | 10.5 | 53.9 | 17.9 | 53.9 |
| Private, after 20 updates | 11.4 | 54.2 | 18.9 | 54.1 |
| Private, a second after a flood | 11.5 | 56.2 | 19.6 | 56.1 |
| With its share of what others use too (PSS), after 20 updates | 13.3 | 78.6 | 20.6 | 78.7 |
| On the GPU, after 20 updates | 0 | 35 | 0 | 67 |

- The client is 1.5 to 2.6 MiB of that. Swen's pages are ordinary memory and counted.
- Only 0.2 s after a flood Ghostty held 103 MiB. That is its scrollback: without one it stayed
  at 57, and a second later the two were 2 MiB apart.
- Another Ghostty was running on the desktop, so some pages of the measured one count as
  shared. Alone, its private memory would be higher.
- The GPU has no memory of its own here. Its row may overlap with the others.
- Swen and its client have 3 threads, Ghostty 21.

| On disk | Swen | Ghostty |
| --- | ---: | ---: |
| Own files, MiB | 4.1 | 31 |
| Linked libraries | 29 | 116 |
| Their size, MiB | 15.6 | 105 |

Swen's own files are Swen (2.0 MiB), the client (0.03) and libghostty-vt (2.1), which is also
among its libraries. Ghostty's are its whole package; `--footprint` counts the 29 MiB of its
program and data. Both use 25 of the same libraries. What is loaded while running, such as
graphics drivers, is not counted.
