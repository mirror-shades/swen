# Performance

Swen should cost far less than a traditional UI toolkit. This is what that means in
numbers, and where it stands.

## Targets

| | Target | Now | |
| --- | --- | --- | --- |
| Doing nothing | no CPU at all | none measured | met |
| Changing one word, 100 boxes | no more than Qt's 0.77 ms | 0.55 ms | met |
| Changing one word, 10,000 boxes | at most twice the cost with 100 | 1.5 times | met |
| The same, before the window | under 0.1 ms | 0.19 ms | **missed** |
| Recolouring 1,000 boxes | half of the faster toolkit | 0.63 of GTK | **missed** |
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
| 100 | Swen | 66 | 14 MB | **0.4 + 0.2** | **2.5 + 0.5** |
| | GTK 4 | 130 | 15 MB | 2.6 + 0.9 | 13.3 + 7.8 |
| | Qt 6 | 70 | 23 MB | 0.6 + 0.2 | 5.5 + 0.8 |
| 1,000 | Swen | 105 | 16 MB | **0.4 + 0.1** | **15.4 + 2.1** |
| | GTK 4 | 182 | 18 MB | 9.8 + 0.8 | 21.9 + 5.8 |
| | Qt 6 | 88 | 30 MB | 0.8 + 0.1 | 39.2 + 2.5 |
| 10,000 | Swen | 448 | 43 MB | **0.7 + 0.2** | **43 + 2** |
| | GTK 4 | 896 | 49 MB | 75.7 + 0.7 | 131 + 4 |
| | Qt 6 | 451 | 48 MB | 2.3 + 0.1 | 5581 + 10 |

**Compare within a size, not between sizes or days.** The processor changes speed as
it runs, and the same figure can be two to three times higher in another run. The
order of the three stayed the same for changing one word.

## What it says

- **Swen has the cheapest small and big changes at every size here.**
- **Keeping positions mattered most in big scenes.** Following one changed word among
  10,000 boxes takes about 3 us. Laying everything out took 18,264 us. The kept
  positions cost about 7 MB with 10,000 boxes.
- **Going through long flat lists is what is left.** Painting one word takes 20 us
  with 100 boxes and 180 us with 10,000, because every box is checked against the
  damage.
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
