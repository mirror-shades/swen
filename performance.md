# Performance

Swen should cost far less than a traditional UI toolkit. This is what that means in
numbers, and where it stands.

## Targets

| | Target | Now | |
| --- | --- | --- | --- |
| Doing nothing | no CPU at all | none measured | met |
| Changing one word, 100 boxes | no more than Qt's 0.73 ms | 0.74 ms | level |
| Changing one word, 10,000 boxes | at most twice the cost with 100 | 21 times | **missed** |
| Recolouring 1,000 boxes | half of the faster toolkit | 0.6 of GTK | close |
| Memory, 1,000 boxes | under 20 MB | 15 MB | met |
| Input to screen | not set | not measured | |

Times include what the display server spends.

## Comparison

`doxa run build.doxa -- compare`, 2026-12-22, i7-7500U. The same window in each: a
grid of coloured boxes with a word in each. 500 are visible and the rest are below
the edge. CPU time in milliseconds per change, with the display server's share after
the plus. Medians of three runs.

| Boxes | | Start | Memory | Change one word | Recolour all |
| --- | --- | --- | --- | --- | --- |
| 100 | Swen | 66 | 14 MB | **0.6 + 0.1** | **2.0 + 0.4** |
| | GTK 4 | 174 | 15 MB | 2.5 + 0.8 | 11.1 + 5.9 |
| | Qt 6 | 69 | 23 MB | **0.6 + 0.2** | 3.8 + 0.7 |
| 1,000 | Swen | 117 | 15 MB | 2.4 + 0.1 | **13.9 + 1.5** |
| | GTK 4 | 228 | 18 MB | 9.2 + 0.7 | 20.9 + 4.5 |
| | Qt 6 | 122 | 30 MB | **0.7 + 0.2** | 37.4 + 3.5 |
| 10,000 | Swen | 283 | 36 MB | 15.6 + 0.1 | **41 + 1** |
| | GTK 4 | 545 | 49 MB | 46.6 + 0.4 | 93 + 3 |
| | Qt 6 | 325 | 48 MB | **1.6 + 0.1** | 3010 + 5 |

**Compare within a size, not between sizes or days.** The processor changes speed as
it runs, and the same figure can be two to three times higher in another run. The
order of the three stayed the same for changing one word.

## What it says

- **Small windows are fine.** Swen is level with Qt for one word and ahead of both
  for recolouring everything.
- **Layout is what is left.** Every change lays out everything, so one word costs
  more the more boxes there are. That is 82% of the time spent before the window with
  100 boxes and 96% with 10,000.
- **Sending only the changed part mattered.** Swen used to copy the whole window for
  every change: one word among 100 boxes cost 3.4 + 2.2 ms, against 0.7 + 0.3 for Qt
  in the same run.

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
