# Efficiency plan

Being ahead of Qt is not the measure any more. This compares Swen with the least that the
same work can cost, and plans the way there. Everything here was measured on 2026-12-23,
most of it with trials in a copy of Swen. **Steps 1 to 3 are built since;** "today"
below is from before them.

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

Built, except for the last item. CPU ms for one change with 500 boxes, on a machine with
other work going on:

| | Before | Now | Qt Widgets |
| --- | --- | --- | --- |
| 20 boxes far apart | 3.9 | 0.27 | 0.34 |
| Every word, under something opaque | 5.5 | 0.86 | 0.10 |
| Dragged, 1,000 steps a second, by an app | 0.13 | 0.07 | 0.18 |

- [x] **One frame for each refresh of the screen.** What has arrived goes into one frame, and a
      change after a pause is drawn at once. 1,000 changes in a second are 60 frames.
      `--hz` sets another rate, and 0 draws every change by itself, as the race needs.
- [x] **Changes far apart stay apart.** Up to 32 areas, joined where little lies between them.
      The rows of a grid would otherwise be painted one by one.
- [x] **Skip what is covered.** The layout knows the large boxes nothing shows through. A change
      under one damages nothing, and painting begins at the topmost that hides an area. That
      made scrolling 18% cheaper too, as backgrounds are filled once.
- [ ] **Do not work on what is covered either.** With nothing painted at all, 500 covered words
      still take 8.5 million instructions, and Qt Widgets 0.8: it stores the text and stops.
      So measure and lay out a text when it is first seen, and make its op cheaper, which
      takes 8,200 instructions. Better still, tell an app that it is covered, so that it
      sends nothing. *Not tried.*

### 2. Draw boxes, corners and letters without Cairo

Built. Thousand instructions for one change with 500 boxes, X server left out, before and
after this step:

| | Before | Now | |
| --- | --- | --- | --- |
| One word | 92 | 64 | -30% |
| Dragged | 164 | 86 | -48% |
| Scrolled, all drawn again | 16,890 | 9,016 | -47% |
| 20 rows replaced | 3,116 | 2,735 | -12% |
| Every word | 25,771 | 15,192 | -41% |
| Every color | 17,141 | 9,570 | -44% |
| **Every color, rounded** | 50,918 | 11,403 | **-78%** |
| Every color, half transparent | 21,126 | 13,471 | -36% |
| Pile of 100 large see-through boxes | 111,931 | 115,251 | +3% |
| 20 boxes far apart | 1,419 | 808 | -43% |
| Every word, under something opaque | 8,465 | 5,594 | -34% |
| 40 lines of 140 letters | 18,004 | 13,061 | -27% |
| Everything hidden, and shown again | 9,145 | 5,386 | -41% |
| Everything fades | 27,090 | 19,141 | -29% |

In time, large changes take about half of what they did, and a full repaint of 1,000 rounded
boxes 1.4 ms in place of 9.4, or in rounded clips 2.1 in place of 14.1
([performance.md](./performance.md)).

- [x] **Draw straight into the window's memory.** Swen drew on a canvas of its own and SDL
      copied it. SDL takes that memory away when the window changes, so Swen asks before
      every frame, and opens a new canvas and draws all of it if it is gone. A window that
      is not as large as the desktop still gets the copy.
- [x] **Fill plain boxes directly**, and leave out the black clear when an opaque box covers it.
- [x] **Keep the corners.** The edge of a rounded box depends only on its radius, so Cairo
      draws it once and it is used for every box.
- [x] **Keep the letters.** The same for each ASCII letter of a font and size. This also
      measures text by adding up widths. At most 2 MB, and fonts up to 72 pixels. Their coverage is
      kept [once per channel](performance.md#scrolling-by-several-lines).
- [x] **Clips without Cairo**, more than was planned: rounded, turned and between pixels. Keep
      the pixels under the edge, draw the contents, and mix the edge back. So what is inside a
      clip or a fading group is drawn directly as well.

Cairo stays for what is turned, scaled, between two pixels or not ASCII.

**It looks the same, with two exceptions.** Random scenes were drawn by Swen before and
after. Without clips all but a few pixels are within 4 levels of 255. The exceptions:

- Where a clip's edge cuts several boxes, the edge is now mixed once and not for every box,
  so what lies below shines through less. Cairo also ignored such an edge for text.
- Where two letters touch, Cairo adds up their edges and Swen puts one over the other. That
  is up to 13 levels in a pixel or two.

**Limits against apps.** Clips and layers inside each other could take any amount of memory.
Now they hold 8 times the canvas, and beyond that only lose their edge or their fading.

### 3. Read markup without making strings

Built. Loading took 610 instructions for each byte of markup, as every word, bracket and digit
became a string in a struct that was copied, in a list of all of them. Now `scan.zig` stands
at one word at a time, and the parser in Doxa gets numbers. Lines and columns are only counted
for a mistake.

| | Before | Now | Qt Widgets |
| --- | --- | --- | --- |
| Start with 5,000 boxes, CPU | 143 ms | **59 ms** | 127 ms |
| The same, million instructions | 673 | 260 | |
| 20 rows replaced, 500 boxes | 0.49 ms | **0.24 ms** | 1.8 ms |
| The same, thousand instructions | 2,749 | 1,022 | |

The start with 500 boxes went from 50 to 42 ms (14 turns each), where Qt takes 42 to 51. Most of
what is left does not depend on the number of boxes (step 6).

- [x] Take the text apart in Zig.
- [x] 5,000 damaged files give the same scene or the same error as before. With several
      mistakes in a file, the first one is named now; it used to be the first misspelled one.

### 4. Scroll and move windows without drawing again

- [x] **Reuse text rows on a full-window scroll.** Swen can
      [copy the previous pixels](performance.md#reusing-scrolled-lines) and draw the new
      lines, [however many there are](performance.md#scrolling-by-several-lines). Scrolling
      down and general scenes remain open.
- [x] **Send only the new text row.** [ScrollText](performance.md#sending-one-row)
      cut the terminal scroll batch from 2,100 to 103 bytes and saved another
      14% of CPU including Sway.
- [x] **[Lay out only the new row](performance.md#laying-out-one-row)** when
      the shifted rows retain their measured dimensions.
- [x] **[Slide the page](performance.md#sliding-the-page)** in its memory, so that most
      scrolls copy one row or none. Saved another 19% of CPU including Sway.
- [x] **[Reuse rows at scale 2](performance.md#scrolling-at-scale-2)**, and at others where
      a row is a whole number of pixels high: 60% less CPU than painting again.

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

- [x] **Store numbers into arrays directly.** In Doxa since `7cb4fc3c`; `@push` still goes
      through the runtime. The same Swen, after step 3, built with Doxa before and after it, in
      thousand instructions: with 50,000 boxes scrolling went from 126,407 to 67,928 (-46%) and
      every color from 59,408 to 50,279 (-15%). With 500, replacing rows takes 21% less and
      the rest 1 to 6%. Loading 5,000 boxes takes 15% less.
- [ ] **Return a struct for less.** Measured alone with `7cb4fc3c`, a call that returns one
      with three fields takes some 350 instructions, `@push` of a number 69. A plain `each`
      over structs takes 6 for an element, as an index does, and a slice of text nothing that
      can be measured: neither needs working around any more.
- [ ] **Blocks that allocate nothing should cost nothing.** After all trials, opening and
      closing blocks is still 21% of replacing rows and 12% of changing a word.
- [ ] **Lend text to Zig from the pool** instead of building a string for each word drawn.

### 6. The way to the screen

- [x] **Measure it on the real desktop.** [Done](./performance.md#on-the-real-desktop-2026-12-23):
      SDL sends the whole window through the GPU for every change, however small.
- [x] **Shared memory on Wayland**, telling Hyprland which part changed.
      [Done](./protocol.md): one word takes 30% less CPU than through SDL and a twentieth of the
      GPU. An earlier trial was slow because SDL marks the whole window as changed after every
      frame.
- [x] **Device scale.** Drawn for the screen's scale, whole or not, and sharp.
- [x] **Copy only what a page missed.** While something scrolled, the next page first got the
      whole last picture, 13 MB, to be painted over at once. Now it gets the few lines that
      differ: a scroll at scale 2 takes 34 ms in place of 41 at 1.1 GHz.
- [x] **Let the GPU read the page where it is** (`udmabuf`). Hyprland took 13 of those 34 ms to
      copy the picture for the GPU. Now a scroll takes 13 ms, every color 14 in place of 32, one
      word 3.1 in place of 3.4, and the GPU 5 ms in place of 13 for a scroll. Of 82 pictures
      taken while everything changed color none was torn; of a Swen that draws on pages
      still shown, 36 of 77 were.
- [ ] **Give pages back.** After the display was behind for a moment, Swen keeps up to four, of
      15 MB each at 2560x1440, where one or two are enough.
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
