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
  detailed comparison below does it better, and there Qt is ahead with 50,000 boxes.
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

## Swen and Qt, 2026-12-23

`compare/race.py`, on a quiet machine (4-7% busy), after bulk changes were made cheaper.
CPU time in milliseconds per change, the X server's included; medians of five runs, or
of three with 50,000 boxes. What is raced is explained in the next section.

| Change | 500: Swen | as an app | Widgets | 5,000: Swen | as an app | Widgets |
| --- | --- | --- | --- | --- | --- | --- |
| One word | 0.04 | 0.07 | 0.05 | 0.04 | 0.08 | 0.21 |
| One box dragged | 0.05 | 0.09 | 0.10 | 0.05 | 0.09 | 0.41 |
| Scrolled | 5.9 | 5.9 | 11.9 | 8.3 | 8.6 | 15.1 |
| 20 replaced | 0.63 | 0.69 | 1.7 | 0.63 | 0.67 | 12.0 |
| Every visible word | 6.8 | 6.7 | 10.7 | 6.6 | 6.6 | 11.4 |
| Every color | 5.3 | 5.4 | 10.9 | 7.0 | 7.2 | 12.1 |
| Every color, rounded | 10.0 | 9.8 | 11.1 | 11.4 | 11.4 | 12.9 |
| Every color, half transparent | 5.8 | 6.0 | 8.1 | 7.5 | 7.7 | 10.1 |
| Pile of large see-through boxes | 13.3 | 13.5 | 18.9 | 13.9 | 13.6 | 22.0 |
| Memory | 15 MB | 18 MB | 28 MB | 30 MB | 33 MB | 33 MB |

| 50,000 boxes | Swen | Widgets |
| --- | --- | --- |
| One word | 0.05 | 3.3 |
| One box dragged | 0.06 | 4.2 |
| Scrolled | 26 | 25 |
| 20 replaced | 0.66 | 91 |
| Every visible word | 6.2 | 14.3 |
| **Every color** | **21.5** | **17.7** |
| **Every color, rounded** | **26.8** | **18.7** |
| **Every color, half transparent** | **21.6** | **15.9** |
| Pile of large see-through boxes | 14.7 | 23.3 |
| **Memory** | **157 MB** | **74 MB** |

- **Where Qt Widgets still wins:** recoloring all of 50,000 boxes, by 20-45%; memory at
  50,000; one word at 500 boxes against an app in its own process; and the time to start
  with up to 5,000 boxes. Scrolling 50,000 is a tie.
- **Rounded boxes are the closest of the large changes** at 500 and 5,000, about 10% apart.

Qt Quick was not raced again; its figures below are from the day before.

## Swen and Qt in detail

*These figures are from before the work described at the end of this section.*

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

Where the app looks cheaper than Swen alone, that is noise too.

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
- **Messages.** Swen has no app protocol yet. Its changes come from inside the
  process, which flatters it.
- **Sharing.** One Swen would serve every app, where each toolkit app pays for its
  own start and memory. That should help Swen, and is not shown here.
- **Virtual lists.** Real GTK and Qt apps avoid making 10,000 widgets. That size
  shows how cost grows, not how a well-made app behaves.
- Delay from input to screen, power, and large screens.
