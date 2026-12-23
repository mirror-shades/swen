# Performance

Swen should cost far less than a traditional UI toolkit. This is what that means in
numbers, and where it stands.

## Targets

| | Target | Now | |
| --- | --- | --- | --- |
| Doing nothing | no CPU at all | none measured | met |
| Changing one word, 100 boxes | under Qt's 0.9 ms | 5.6 ms | **missed** |
| Changing one word, 10,000 boxes | at most twice the cost with 100 | 2.6 times | **missed** |
| Recolouring 1,000 boxes | half of the faster toolkit | 0.56 of GTK | close |
| Memory, 1,000 boxes | under 20 MB | 19 MB | met |
| Input to screen | not set | not measured | |

Times include what the display server spends.

## Comparison

`doxa run build.doxa -- compare`, 2026-12-22, i7-7500U. The same window in each: a
grid of coloured boxes with a word in each. 500 are visible and the rest are below
the edge. CPU time in milliseconds per change, with the display server's share after
the plus. Medians of three runs.

| Boxes | | Start | Memory | Change one word | Recolour all |
| --- | --- | --- | --- | --- | --- |
| 100 | Swen | 71 | 17 MB | 3.4 + 2.2 | 6.5 + 2.6 |
| | GTK 4 | 227 | 15 MB | 2.9 + 0.9 | 13.2 + 7.7 |
| | Qt 6 | 74 | 23 MB | **0.7 + 0.3** | 8.7 + 1.0 |
| 1,000 | Swen | 208 | 19 MB | 7.8 + 2.8 | **26 + 3** |
| | GTK 4 | 489 | 18 MB | 17.1 + 1.3 | 46 + 6 |
| | Qt 6 | 233 | 30 MB | **1.1 + 0.2** | 62 + 4 |
| 10,000 | Swen | 329 | 39 MB | 13.7 + 0.9 | **33 + 1** |
| | GTK 4 | 472 | 49 MB | 34.6 + 0.2 | 68 + 2 |
| | Qt 6 | 384 | 48 MB | **0.8 + 0.1** | 1713 + 2 |

**Compare within a size, not between sizes or days.** The processor changes speed as
it runs, and the same figure can be two to three times higher in another run. The
order of the three stayed the same for changing one word.

## What it says

- **Swen is good at big changes and bad at small ones.** Small ones are what a UI
  mostly does.
- **Showing a frame costs too much.** The whole window is copied for one changed
  word, about 5 ms by the clock, while painting that word takes under 0.5 ms with 100
  boxes. This is most of the gap to Qt in small scenes.
- **Layout costs too much in big scenes.** Every change lays out everything: 2 ms with
  1,000 boxes and 22 ms with 10,000, by the clock. Qt's cost does not grow at all.

## What it leaves out

- **The GPU.** All three drew on the CPU, off screen. On a real desktop GTK usually
  uses the GPU, and SDL shows Swen's picture with it, so the gaps will differ.
- **Messages.** Swen has no app protocol yet. Its changes come from inside the
  process, which flatters it.
- **Sharing.** One Swen would serve every app, where each toolkit app pays for its
  own start and memory. That should help Swen, and is not shown here.
- **Virtual lists.** Real GTK and Qt apps avoid making 10,000 widgets. That size
  shows how cost grows, not how a well-made app behaves.
- Delay from input to screen, power, and large screens.
