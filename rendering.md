# Vector rendering plan

Swen should draw boxes, text and paths with its own small renderer, built on the
sparse strips idea from Raph Levien's talk about Vello. Cairo stays until each
part of it has been replaced by something measurably better.

A **strip** is a run of pixels four high and any width that holds the edge of a
shape. Only edges store coverage. Solid insides are plain rectangles, and empty
areas cost nothing.

**Newer measurements change the order.** Boxes, rounded corners, clips and ASCII text on
whole pixels are drawn without Cairo since, by keeping what was drawn and not with strips.
Strips are now only meant for `path` nodes. [efficiency.md](./efficiency.md) has the figures.

## Where the time goes

Measured 2026-12-22 on an i7-7500U with `doxa run build.doxa -- bench`. Each scene
is 1,000 items on a 1280x720 canvas; boxes are 80x24. Times are medians for a full
repaint, and vary by about 10% between runs.

| Scene | Before | Now |
| --- | --- | --- |
| Square boxes | 2 ms | 2 ms |
| Text labels | 4.7 ms | 4.7 ms |
| Rounded boxes | 9 ms | 9 ms |
| Boxes in rounded clips | 13 ms | 13 ms |
| Translucent boxes | **695 ms** | 4.4 ms |
| Translucent groups of two | **700 ms** | 10 ms |

- **Layers were the emergency.** Each one was allocated and blended at the size of
  the whole repainted area, however small its contents.
- **Curved edges come next.** Rounding the corners makes a box more than four times
  dearer. That is the cost strips are meant to remove.
- **A new renderer would not have sped up small changes.** Repainting a 20-pixel box
  among 1,000 took 0.48 ms, and 0.46 ms of that was layout and damage. Now that both
  only follow what changed, it takes about 0.004 ms.

## Done: stop doing work nobody sees

- [x] Record the bounds of every layer and clip group while building the frame.
      This makes layout up to a tenth slower in scenes full of groups.
- [x] Make a layer only as big as its contents.
- [x] Draw a translucent node that has no children without a layer, by fading its
      colour.
- [x] Skip a layer or clip whose contents are outside the damage.
- [x] Keep the benchmark in the repository, so later steps have something to beat.

## Next: spend less around the drawing

The comparison in [performance.md](./performance.md) shows that small changes are
slow, and that drawing is not why. These two come before strips.

- [x] **Send only the changed part to the window.** The whole window used to be
      copied, about 5 ms for one word.
- [x] **Lay out only what changed.** Positions and group bounds are kept between
      frames, and a group outside the damage is skipped with one check.
- [x] **Split long flat lists into chunks.** A run of up to 64 children is skipped with
      one check. A list whose children have a `z` is still sorted and gone through
      whole.

## Then: strips on the CPU

This helps scenes full of rounded corners and clips. It hardly changes small updates.

```
path ──flatten──> lines ──> tiles ──sort──> strips + solid spans ──> pixels
└──────────────────── Doxa ────────────────────────────────────┘    └ Zig ┘
```

Geometry suits Doxa: lines, tiles and strips are arrays of numbers that die with
the frame. Pixels do not, because Doxa has no SIMD, threads or 32-bit floats. Arrays
of numbers are lent to Zig without a copy, so one call can hand over a whole batch.

- [ ] **Trial first**, now with icons: kept corners already do rounded boxes for less.
      Before: draw the rounded-box scene with strips. Carry on only if it
      takes 4.5 ms or less, half of Cairo's time. If the Doxa half is what is slow,
      try the same steps in Zig before giving up.
- [ ] **Batch the drawing calls.** `host.zig` draws each call at once today. Strips
      need a clip and its contents together, so painting needs an explicit end.
- [ ] **Boxes and rounded boxes**, with Cairo still drawing text on the same canvas.
- [ ] **Clips in three classes.** Inside: draw as if there were no clip. Outside:
      draw nothing. On the edge: combine the two coverages.
- [ ] **Layers** that blend only the tiles they touched.
- [ ] **A `path` node** taking SVG path data: icons, and the first thing apps gain.
      The data is one more run in the text pool, so the scene still holds no
      strings. Fills first; strokes later, as filled outlines.

Two details to get right:

- **Sorting.** Row, column and line number fit in one `int`, so tiles sort as plain
  integers. Doxa's library has no sort, so we write one.
- **Solid insides.** The talk skips over these. Whether the gap between two strips
  is filled depends on the winding carried along the row from the left.

**Done when** the random repaint test passes with no Cairo shapes, and rounded boxes
and clips take at most half the times above.

## After that: text

- [ ] Shape with HarfBuzz and take glyph outlines from FreeType. This also gives us
      font choice.
- [ ] Draw glyphs as strips, through the same code as every other path.
- [ ] Cache them by font, size, glyph and sub-pixel position, in a buffer of fixed
      size that drops the oldest.
- [ ] Remove Cairo, once PNG output has a replacement.

The talk proposes caching glyphs as strips in a linear buffer, which avoids packing
them into a 2D atlas. Vello has since shipped a paged glyph atlas, so measure
small text before settling on strips.

**Done when** the text scene is no slower than Cairo's 4.7 ms.

## Longer term: pixels on the GPU

Start this only when the CPU misses frames in real use, such as full-screen
animation or a 4K display. This follows Vello's hybrid design: the CPU does geometry
and sorting, and the GPU fills pixels.

- [ ] OpenGL ES 3 or GL 3.3, with one instanced quad per strip and coverage in a
      texture. No compute shaders.
- [ ] Buffers of fixed size. When one fills, draw what is there and carry on, so no
      scene can run out of memory.
- [ ] Layers in a fixed pool of tiles, split into more passes when the pool is full.
- [ ] Draw into a texture that is kept between frames, so damage still limits the
      work.
- [ ] Keep the CPU renderer for tests, `swen shot` and machines without a usable GPU,
      and check the GPU's pixels against it.

## Ideas to pick up when something needs them

- **Window shadows** as blurred rounded boxes, computed directly with no blur pass.
- **Gradients and images.**
- **Threads** for filling pixels, in Zig: rows do not depend on each other.
- **Coverage on the GPU.** Bigger 8x8 tiles probably pay off then, so keep the tile
  size a constant.

Not planned: a renderer driven entirely by the GPU, which the talk calls open
research, HDR colour, and conflation-free blending.

## Why not use Vello itself?

It is the fallback if the trial fails. Vello CPU 0.5.0 came out on 2026-12-07 and its
[README](https://github.com/linebender/vello) calls it the more mature of the two
strip renderers. But it is a Rust library, and we found no C interface, so Swen
would need a Rust toolchain and a wrapper of its own. Swen needs few kinds of shape,
and writing them in Doxa is part of the point.
