# Swen roadmap

## Done: the core

- [x] Markup to scene, with located errors.
- [x] Retained scene that stops allocating at its working size.
- [x] Layout with transforms, clips, z order and group opacity.
- [x] Damage tracking: only what changed is repainted.
- [x] Hit-testing through transforms and clips.
- [x] Patch ops, scoped to the app that sends them.
- [x] A window that sleeps until there is an event.

**Known gaps**

- When the text pool fills up, all live text is copied at once: with 4 MB of it,
  one change in several hundred thousand took 140 ms. A text limit per app would
  bound this.
- Text is one line in one font, through Cairo's simple text interface: no shaping,
  wrapping or font choice.
- Cairo draws on the CPU. [rendering.md](./rendering.md) is the plan for replacing
  it. `src/render/skia_shim.cpp`, from the Zig version, is not built.
- Presses are found and printed, not delivered to anyone.
- No device scale.

## Next: speed

[performance.md](./performance.md) has the targets and how Swen compares today.

- [x] Show only the damaged part of the window, not all of it.
- [x] Lay out only what changed.
- [x] Split long flat lists into chunks, so painting can skip most of them.

## Next: apps

[protocol.md](./protocol.md) is the draft plan for how apps connect.

- [ ] Keep the scene when the window is resized; today that reloads the document.
- [ ] A socket protocol: patches in, events out. A batch is parsed and applied inside
      one event's block, so a client cannot make the compositor's memory grow.
- [ ] Limits per app on nodes, text and batch size.
- [ ] Remove an app's nodes when it disconnects.
- [ ] Event subscriptions, pointer movement, keyboard and focus (contract.md,
      sections 4 and 5).
- [ ] A demo app that links no graphics library.

## Later

- [ ] Animations the compositor runs itself, on a frame clock.
- [ ] Shaped, wrapped and editable text.
- [ ] Images.
- [ ] Wayland surfaces as nodes, and running on the hardware without SDL.
