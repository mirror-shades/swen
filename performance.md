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

| Change | Swen | Swen through SDL | Qt Widgets |
| --- | --- | --- | --- |
| One word, 60 a second | **1.0 + 2.5** | 2.4 + 2.5 | 1.1 + 2.6 |
| Scrolled | 28 + 13 | **22 + 3** | 52 + 7 |
| Every color | 20 + 13 | **22 + 3** | 40 + 9 |
| GPU ms, one word | **0.4** | 8.1 | 1.1 |
| GPU ms, scrolled | 16 | **12** | 17 |
| Memory, MB, with the app | 56 | 51, and more on the GPU | 54 |

- **For one word** Swen takes 6% less than Qt, and 30% less than through SDL.
- **For large changes** it takes about a third less than Qt, but **a third to two thirds more
  than through SDL**: Hyprland has to take in 14 MB for each frame, where SDL hands over a
  picture that is on the GPU already. For Qt, which shares memory too, Hyprland takes less
  than for Swen; held to the 18 frames a second that Qt made, Swen came close to it.
  [Two ways to make it cheaper](./efficiency.md#6-the-way-to-the-screen) came after this table.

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
