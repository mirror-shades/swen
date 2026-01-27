## Step-by-step implementation plan (LLM-executable)

### 0) Preparation + guardrails
- **Goal**: introduce stable node identity + ownership, centralize node storage, enforce permissioned mutations, then refactor subtrees and add rendering + input features with tests.
- **Scope (v0 truth)**:
  - Linux-first development (other platforms are not supported/tested yet).
  - Single renderer backend: Skia Ganesh (OpenGL). SDL2 is a temporary host for window + events + GL context.
  - Wayland legacy surface hosting is **out of scope** until native apps are working (later milestone).
- **Before changing code**:
  - Read: `readme.md`, `contract.md`, and any relevant types in `src/core/types.zig`, `src/core/workspaces.zig`, `src/render/compositor.zig`, `src/parsing/*`, `src/codegen/*`.
  - Identify where “scene graph / nodes” currently exist (or are implied) and where “desktop/apps/wayland” trees are represented.
  - Decide where new types/APIs should live (prefer `src/core/types.zig` for shared types, new `src/core/scene.zig` or similar for store/API if appropriate).
- **Definition of done**: each step below has a “Done when” checklist; do not proceed until it passes.

### 1) Define `NodeId` and `Owner` types
- **Create types**:
  - Add a `NodeId` type that is cheap to copy, comparable, and safe to use as a key (e.g., wrapper around an integer with explicit invalid value, if needed).
  - Add an `Owner` type representing who can mutate a node (e.g., workspace/app/wayland/system; pick whatever matches your domain model).
- **Thread through minimal call sites**:
  - Find current node references (pointers/indices) and introduce `NodeId` as the stable external handle.
  - Update any public APIs that refer to nodes to accept/return `NodeId` instead of raw pointers/indices.
- **Done when**:
  - Code compiles.
  - All node references that cross module boundaries use `NodeId` (internal store can still use indices/pointers).

### 2) Introduce a global `Scene` node store
- **Design store responsibilities**:
  - Own allocation/lifetime of nodes.
  - Provide lookup: `get(node_id) -> *Node` (const/mutable variants as needed).
  - Provide parent/child relationships and iteration helpers (or define where those live).
- **Implement**:
  - Create `Scene` struct and node container (hash map / array list + free list / arena; keep it simple first).
  - Ensure `NodeId` generation is monotonic or otherwise collision-safe for this runtime.
  - Add basic CRUD: create node, delete node (or mark-dead), attach/detach child, set parent.
- **Integrate**:
  - Identify the “root” of the graph (e.g., `root.swen` implies a root concept) and ensure there is a well-known root node id.
  - Wire `Scene` into the main runtime entry (likely `src/main.zig` and/or workspace init).
- **Done when**:
  - There is a single canonical place where nodes live (no duplicate ad-hoc node allocations elsewhere).
  - You can create a few nodes, parent them, and query them without crashes/leaks in debug builds.

### 3) Add a permission-checked mutation API
- **Define API shape**:
  - Mutations should go through a `Scene` method that requires an `Owner` (or a “capability token” derived from `Owner`).
  - Read-only access should not require `Owner`.
- **Implement checks**:
  - Define which owner(s) can mutate which nodes (e.g., node stores an owning `Owner`, or store maintains an owner map).
  - For each mutating method (set parent, set properties, delete, etc.), enforce permission before applying.
  - Ensure failures return explicit errors (Zig error sets) rather than silently ignoring.
- **Refactor call sites**:
  - Replace direct node writes with calls into the permissioned API.
- **Done when**:
  - Mutations fail with a clear error when called by the wrong `Owner`.
  - All non-test mutation call sites go through the permissioned API.

### 4) Refactor `desktop/apps/wayland` subtrees to use the new store
- **Locate representation**:
  - Identify how “desktop” and “apps” are currently modeled (likely scattered across `src/core/workspaces.zig` and rendering).
- **Refactor to nodes**:
  - Represent each subtree root as a node in `Scene`.
  - Move child management to `Scene` relationships (parent/children).
  - Ensure each subtree has a clear owner and uses the permissioned API.
- **Preserve behavior**:
  - Ensure ordering/layout behavior stays equivalent (or document intentional changes).
- **Done when**:
  - Desktop/apps trees are expressed in terms of `NodeId` + `Scene`.
  - No remaining code directly mutates old subtree structures.

> Note: the “wayland” subtree is a later milestone; for v0, focus on desktop + native apps.

### 5) Implement properties: `Z`, `clip`, `hittest`, `opacity`
- **Define property schema**:
  - Add fields to node data (or a property component) for:
    - `Z` (ordering / depth)
    - `clip` (rect or shape; pick minimal representation first)
    - `hittest` (enabled/disabled, or policy)
    - `opacity` (0..1 or fixed-point; define clamping rules)
- **Mutation + defaults**:
  - Provide permissioned setters/getters for each property.
  - Define sane defaults (e.g., Z=0, no clip, hittest enabled, opacity=1).
- **Rendering integration**:
  - Update compositor/path to respect `Z` ordering and `opacity`.
  - Apply `clip` during render composition (even if simplistic first).
- **Done when**:
  - Visual ordering changes when Z changes.
  - Opacity affects rendering.
  - Clip is applied (even if only rectangular clipping in v1).

### 6) Add hit-test and input routing
- **Hit-test**:
  - Implement a function `hitTest(scene, point) -> ?NodeId` that:
    - Traverses nodes in correct order (top-most first; usually descending Z + painter’s order).
    - Respects `clip` and `hittest` policy.
    - Accounts for transforms if they exist; if not, document limitation.
- **Routing**:
  - Define input events and dispatch path (e.g., mouse down/move/up, scroll, key).
  - Route events to the hit node and/or bubble/capture if your model needs it.
  - Ensure ownership/permissions are respected where relevant (e.g., who may register handlers).
- **Done when**:
  - Clicking different overlapping nodes selects the top-most one.
  - Nodes with `hittest` disabled are skipped.
  - Clip prevents hits outside clipped region.

### 7) Update lowering and add tests
- **Lowering/codegen updates**:
  - Find where tree/layering is “lowered” (likely `src/codegen/*` and/or `src/render/compositor.zig`).
  - Update it to consume the `Scene` store + node properties.
  - Keep interfaces stable where possible; otherwise update callers.
- **Tests**:
  - Add unit tests for:
    - Node creation/parenting and stable `NodeId` behavior
    - Permission enforcement (allowed vs denied mutations)
    - Z ordering
    - Hit-test ordering + clip + hittest
  - Add at least one integration-ish test that builds a small scene and asserts render/input results.
- **Verification**:
  - Run: `zig build test` (or whatever build target exists) and ensure green.
- **Done when**:
  - Tests cover the new behavior and pass.
  - Manual sanity: run the app and confirm rendering + input still works for basic scenarios.
