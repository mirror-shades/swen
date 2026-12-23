# Memory: the plan

50,000 boxes are 100,000 nodes and took 157 MB; Qt Widgets takes 74 (performance.md).
About 42 MB of it was data, 58 were buffers left behind when arrays grew, 17 the unused
ends of arrays, and 35-40 everything else.

Doxa changed on 2026-12-23: a buffer of 1 MiB or more has pages of its own, which go back
when the array grows, and spare room is left untouched. The size is set with
`--large-array-kib`, and `build.doxa` sets it to 128. Measured, with Swen unchanged:

| | 50,000 boxes | 5,000 | 500 |
| --- | --- | --- | --- |
| Before | 157 MB | 31 MB | 15 MB |
| From 1 MiB on, Doxa's default | 118 | 29 | 15 |
| **From 128 KiB on, as Swen is built** | **84** | **25** | **15** |
| From 32 KiB on (tried in a copy) | 80 | 21 | 15 |

An array of 100,000 numbers passes through 512, 256 and 128 KiB before it reaches 1 MiB,
and by default leaves those behind: about 33 MB over all arrays. Instructions for a change stay
within 3% of before, and fall by 6% for every color of 50,000 boxes.

**So part A is on hold.** It has nothing left to do that is worth a pause. Part B is worth about 16 MB at 50,000 boxes either way, which would give about 68.

## What it rests on

Measured in Doxa with arrays of 100,000 numbers, which need 781 KB:

(Before the change in Doxa.)

- Pushed one at a time an array takes 2,072 KB. Returned from a function it takes 860: the
  copy has its exact size, and the function's block takes the rest with it.
- Room made beforehand is filled for nothing. One push past it takes 2,800 KB, and with
  every array of the scene full at the same slot, all of them grow at once.
- Arrays cut into pages would never leave anything behind, but a read takes 1.5 ns in
  place of 0.5. Not worth it.

## Part A: a scene of the right size (on hold)

1. **Load in a block of its own.** A function loads the document, adds an eighth more free
   slots, and returns the scene. What loading left behind goes with its block, tokens and
   source included. First to be checked: that a whole `Scene`, with its text pool, is
   returned at its exact size. At the peak both copies are there.
2. **The layout likewise.** It is made after the scene, so its arrays can be made at the
   scene's size at once, by a function for each.
3. **Growing later.** When fewer than 1 in 16 slots are free, or an array had to grow, the
   scene moves to a new block with an eighth to spare. It cannot go by way of `kept`, as
   sparse scenes do now: `kept` lives as long as Swen, and would hold on to its own copy.
   Instead the arrays wait in memory from the system (a small `shelf.zig`), the block
   ends, and the next one takes them back and frees the shelf. Slots stay as they are, so
   the layout moves along and nothing is laid out or painted again.
4. **When.** Only when nothing has happened for a second, as it is a pause. The simple way of
   copying takes 3.7 ms an array of 100,000, or some 200 ms for all. The aim is under
   20 ms, by handing over whole arrays. If that cannot be had, step 3 waits.

Steps 1 and 2 are small and bring nearly all of it for a document. Step 3 is for apps,
whose nodes arrive while Swen runs.

## Part B: less for each node

A node takes 437 bytes. In the order of what they give for the work:

| Step | Bytes less | How |
| --- | --- | --- |
| 1. A node's own transform | 40 | Only `transform` nodes can have one. They get an index into a table; the rest have position alone |
| 2. Its place in the world | 24 | Position, and the nearest transform above, whose turn and scale all below it share |
| 3. `reach` | 32 | Worked out from `box` and `inside` where it is asked for |
| 4. `inside` | 24 | Only for nodes with children, in a table. Without any it is empty |
| 5. Color, size | 16 | `fill` and `ink` share an array, as no node has both; so do `radius` and `text_size` |
| 6. Text runs | 16 | Offset and length in one number |
| 7. Hash of the id, kind | 15 | The hash worked out again when needed; the kind as a byte |

Together 167 bytes, which leaves 270. Steps 1 to 4 are 120 of them. Steps 5 to 7 are only
worth doing if the target is missed without them.

The tables have free lists of their own, and are part of what moves in part A.

## Order

1. B1 and B2, together, since both change how a node is placed.
2. B3 and B4.
3. B5 to B7, if needed.

## Checks at every step

- Memory at 500, 5,000 and 50,000 boxes, after loading and again after adding 1 node, 1 in 8
  and as many again. A test fails if one more node costs more than 1 MB.
- The random layout and pixel tests that exist, which compare with a fresh start.
- Instructions for one word, every color and a scroll. More than 5% above today needs a
  reason: B2 to B4 trade memory for a little work, and scrolling uses them most.
- Six greedy apps, 3,000 connections and the soak test still settle.

**Target:** under 74 MB at 50,000 boxes, which needs part B.
