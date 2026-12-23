# Efficiency plan

Being ahead of Qt is not the measure any more. This compares Swen with the least that the
same work can cost, and plans the way there. Everything here was measured on 2026-12-23,
most of it with trials in a copy of Swen. **None of it is built yet.**

## How far off Swen is

CPU time for one change in ms, 500 boxes with a word in each, the X server's share included:

| | Today | With the trials | The least |
| --- | --- | --- | --- |
| Every color | 4.8 | 2.7 | 0.7 and the letters |
| Every word | 5.8 | 3.4 | 0.7 and the letters |
| Every color, rounded | 9.1 | 3.1 | 0.7 and the letters |
| 40 lines of 140 letters | 4.5 | 3.4 | 0.7 and the letters |
| Scrolled | 5.0 | 2.9, or about 1.4 by moving the picture | 0.7 |
| **20 boxes far apart** | **3.9** | **0.14** | 20 small boxes |
| **Every word, under something opaque** | **5.5** | **3.2** | nothing |

*The least* is writing every pixel once (0.30 ms) and the display server's copy (0.36). Both
versions were raced in turn on a quiet machine, medians of five runs. Moving the picture is
the sum of its parts, measured one by one (step 4).

Instructions do not depend on what else runs. In millions for one change:

| | Today | All trials |
| --- | --- | --- |
| One word | 0.098 | 0.064 |
| **20 boxes far apart** | **13.9** | **0.81** |
| Every color | 16.1 | 10.2 |
| Every color, rounded | 67.8 | 19.1 |
| Every word | 26.0 | 17.5 |
| Scrolled, all drawn again | 20.4 | 13.1 |
| 20 rows replaced | 3.5 | 1.9 |
| Pile of 100 large see-through boxes | 146 | 151 |
| Start with 50,000 boxes | 6,570 | 2,118 |

Qt Widgets still starts faster today: 42 ms against 45 with 500 boxes, and 89 against 134 with
5,000. With the trials Swen takes 35 and 73. Memory with 500 boxes goes from 15 to 12 MB.

## The plan

In the order of what it gives in daily use for the work it takes.

### 1. Do not draw what nobody sees

Small steps, and what Swen loses most by against Qt Widgets: 20 boxes far apart take 3.9 ms
against 0.33, and 500 words under something opaque 5.5 against 0.09.

- [ ] **One frame for each refresh of the screen.** Swen draws every message by itself: 300
      waiting changes are 300 frames. A box dragged by a mouse with 1,000 steps a second is
      drawn as often and takes 13% of a core. At 60 steps it takes about 1%. Qt Widgets draws
      each step too, and takes 16%.
      Take all waiting messages first, and draw at once only if the last frame is at least
      one refresh old, so that a single change is not delayed.
- [ ] **Changes far apart stay apart.** Damage is at most 8 rectangles; after that they merge
      into ones that cover the window. 8 changed boxes cost 0.6 million instructions, 9 cost
      4.8. Any dashboard does this, or a few apps at once. *Trial:* 32 rectangles, joined
      where that adds the least to paint. It makes a change of everything 12% dearer, so a
      window that is mostly damaged should become one rectangle at once.
- [ ] **Skip what is covered.** A change under another window costs as much as one in plain
      view (26.1 and 26.2 million). Leave out damage that lies fully under a later opaque box,
      and begin painting at the topmost opaque box that covers the damage. That also saves
      filling the window once for each background: three times in a full-size panel, of which
      one is seen. *Not tried.*
- [ ] **Do not work on what is covered either.** With nothing painted at all, 500 covered words
      still take 7.6 million instructions with the trials, and Qt Widgets 0.8: it stores the
      text and stops. So measure and lay out a text when it is first seen, and make its op
      cheaper, which takes 8,200 instructions. Better still, tell an app that it is covered, so
      that it sends nothing. *Not tried.*

### 2. Draw boxes, corners and letters without Cairo

*Trial:* 400 lines in `host.zig`. The pictures of all nine race cases are the same as Cairo's
in every pixel, and the random repaint tests pass.

- [ ] **Draw straight into the window's memory.** Swen draws on a canvas of its own and SDL
      copies it, pixel by pixel: 16-24% of every large change, and 3.7 MB.
- [ ] **Fill plain boxes directly**, and leave out the black clear when an opaque box covers it.
- [ ] **Keep the corners.** The edge of a rounded box depends only on its radius, so Cairo
      draws it once and it is used for every box.
- [ ] **Keep the letters.** The same for each ASCII letter of a font and size. This also
      measures text by adding up widths.
- [ ] **Rounded clips** by the same means: keep the pixels under the four corners, draw the
      contents, and blend the corners back. No layer, and no path as a clip. *Not tried.*

Cairo stays for what is turned, scaled, between two pixels or not ASCII. Both draw on one
canvas, and that is where the mistakes were. The trial had two that all nine race pictures
missed and the random tests found: a clear left out under a clip, and Cairo taking a canvas
for empty that had been drawn on.

### 3. Read markup without making strings

Loading takes 610 instructions for each byte of markup, as every word, bracket and digit
becomes a string in a struct that is copied. Every row an app adds goes the same way.

- [ ] *Trial:* the text is taken apart in Zig, and the parser in Doxa sees numbers. Loading
      5,000 boxes takes 59% of the instructions, and 42% with the change in Doxa of step 5.
      Replacing 20 rows takes 60%. All tests pass, the wording of errors included.

### 4. Scroll and move windows without drawing again

- [ ] **Move the picture**, then draw the part that came into view and what lies on top.
      *Trial:* 0.6 ms in place of 2.3 for drawing (already with step 2), and no pixel
      differs from a full repaint. Needs an opaque background that scrolls along or has one
      color; otherwise all is drawn as now.
- [ ] **Positions relative to what scrolls.** The layout visits every node under the one that
      moved: 0.4 ms with 500 boxes, 8 ms with 50,000. Nodes under a transform already share a
      row that turns them. A scrolling box and every app window would have such a row, and
      moving it changes one row. Kept bounds must then be relative too, and be cut to clips
      when they are used. This is the largest change in the plan. *Not tried.*
- [ ] **An op for it**, so that Swen need not guess: a clipping node with a scroll offset.

### 5. In Doxa

- [ ] **Store numbers into arrays directly.** The index is checked in place, and then a call
      into the runtime checks it again: about 60 instructions for a write. Fixed arrays do it
      in one. *Trial in a copy of the compiler,* some 45 lines, `@push` included: scrolling
      50,000 boxes takes 43% less, their colors 18%, loading 15%. Swen's tests pass; Doxa's
      own were not run.
- [ ] **Blocks that allocate nothing should cost nothing.** After all trials, opening and
      closing blocks is still 21% of replacing rows and 12% of changing a word.
- [ ] **Lend text to Zig from the pool** instead of building a string for each word drawn.

### 6. The way to the screen

- [ ] **Measure it on the real desktop first.** Under Hyprland, SDL draws with the GPU, and a
      small change every 60th of a second took 1.4 ms in Swen and 1.0 in Hyprland
      ([protocol.md](./protocol.md)). Off screen it takes 0.2. So for small changes this may be
      larger than all of the above. To try: memory that the GPU can read as it is, so nobody
      copies, and telling Hyprland which part changed.
- [ ] **Make the way from an app shorter.** One word takes Swen 28 us by itself and 58 from an
      app, both processes counted, against 35 in Qt Widgets. The 30 between are messages and
      two processes waking each other. *Not tried.*
- [ ] **No input method until there is a text field.** On X11, loading it is about a quarter of
      the start of a small app. Finding the font is most of another fifth.

## What the Vello talk is worth now

| Idea | Verdict |
| --- | --- |
| Keep what was drawn | **The most useful one.** The talk calls it important for UIs; we had planned it for letters only. It holds for corners and for the whole picture when scrolling |
| Sparse strips | Only for `path` nodes, such as icons. The trial they had to win was rounded boxes, and kept corners do those with 28% of the instructions and no geometry |
| Clips in three classes | Yes, in the simple form of step 2 |
| Vectors (SIMD) | Yes, by hand in Zig. The compiler had left the plain fill at one pixel a time; writing it out made every color 38% cheaper. Vectors of 32 bytes blend 1.5 times as fast as those of 16 |
| Tiles that fit the cache | Not for ordinary windows, where they gained nothing. In a pile of 100 see-through boxes they are 3 times as fast. For later |
| Threads | Not now. They shorten the wait, not the work, and frames are heading for 1-3 ms |
| Pixels on the GPU | Unchanged: when the CPU misses frames in real use |

## Checks at every step

- The race's pictures equal to those before in every pixel, `compare/race.py --check` against
  Qt, and the random repaint tests.
- Instructions for every case in the tables, and those of `--cases=more`: boxes far apart,
  covered changes, long lines, and 1,000 changes a second.
- A step that makes anything more than 5% dearer needs a reason.

## Targets

| | Today | Target |
| --- | --- | --- |
| Every color or word, 500 boxes | 4.6-5.3 ms | under 3 ms, then 1.5 |
| The same, rounded | 8.6 ms | under 3.5 ms |
| Scrolled, with any number of boxes | 4.8-16.0 ms | under 1.5 ms |
| 20 changes far apart | 3.9 ms, Qt 0.33 | under 0.2 ms |
| 1,000 changes a second | 13% of a core, Qt 16% | under 2% |
| 500 changes under a window | 5.5 ms, Qt 0.09 | about 1 ms, then nothing |
| Start with 5,000 boxes | 134 ms, Qt 89 | under 80 ms |
| Memory of an empty desktop | 12.2 MB | under 9 MB |
