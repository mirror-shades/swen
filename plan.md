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

- A message is applied whole. One with 2,000 nodes and 677 KB of text takes 5 ms, but
  30 to 55 while the processor is still at its lowest speed. When 16 apps begin to send
  such messages at once, a change beside them can wait 0.1 s.
- Text is one line in one font, with letters from Cairo's simple text interface: no shaping,
  wrapping or font choice.
- Everything is drawn on the CPU, and what is turned, scaled or not ASCII by Cairo.
  [rendering.md](./rendering.md) is the plan for replacing it. `src/render/skia_shim.cpp`, from the Zig version, is not built.
- Apps are not put in a sandbox: [security.md](./security.md).
- Boxes whose edges fall between pixels are drawn by Cairo, with soft edges. On a screen with a
  scale such as 1.25 that is most of them.

## Next: speed

[performance.md](./performance.md) has the targets and how Swen compares today.

- [x] Show only the damaged part of the window, not all of it.
- [x] Lay out only what changed.
- [x] Split long flat lists into chunks, so painting can skip most of them.
- [x] Let a node's id be a number, which is found faster than a text.
- [x] Skip the layout for nodes that only change color.
- [x] Write changes straight into the message, and apply them while reading it.
- [x] Race against Qt again on a quiet machine, now that bulk changes are cheaper.
- [x] Halve the memory of large scenes: [memory.md](./memory.md).
- [ ] Get close to the least the work can cost: [efficiency.md](./efficiency.md).

## Next: apps

[protocol.md](./protocol.md) is the draft plan for how apps connect.

- [x] Keep the scene when the window is resized.
- [x] A socket protocol: patches in. A batch is parsed and applied inside one event's
      block, and gone after it.
- [x] Remove an app's nodes when it disconnects.
- [x] Limits on nodes and text, for each app and for all together.
- [x] Event subscriptions, pointer, keyboard and focus, safe against other apps:
      [security.md](./security.md).
- [x] A launcher, compared with rofi: [performance.md](./performance.md).
- [ ] Start apps in a sandbox.
- [x] A demo app that links no graphics library.

## Later

- [ ] Animations the compositor runs itself, on a frame clock.
- [ ] Shaped, wrapped and editable text.
- [ ] Images.
- [ ] Wayland surfaces as nodes.
- [ ] Running on the hardware without SDL: drawn on the CPU into plain screen memory,
      only the changed part. The GPU is started when the first window hands over a GPU
      picture, or if large constant changes turn out to need it, and is stopped a while
      after the last. Memory, power and the time to start it are to be measured.
