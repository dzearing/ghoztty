# One app model, three thin frontends

T4406, 2026-12-19. Design only; the migration steps are filed as tasks (end of
this file).

## Why

The user asked (2026-12-16) whether a Rust rewrite would raise quality or let
Windows share more code with the Mac. The answer was that the language is not
the lever, the duplication is. In a sample of 440 fix tasks, 17% of
product-side records were parity gaps (behaviour the Mac had and a port did
not), and 37% of the real defects were plain logic errors in code that exists
once per platform. Every decision written three times is three chances to get
it wrong and two chances for the copies to drift. A third frontend (GTK, in
bring-up since 2026-11-21) multiplies both.

The cure is structural. Each **decision** (which pane a `--target` names, what
a closed pane's sibling becomes, which sessions a restore attaches) lives once,
in `src/`, pure and unit-tested in the `none` lane. Each frontend keeps only
what is genuinely native: windows, views, input, painting, animation, the
socket or pipe.

## Where we actually stand (read from the tree, 2026-12-19)

The task was filed believing all three areas existed three times. They don't.
The two Zig frontends already share most of the model. **The duplication that
remains is Swift versus Zig.**

| Area | Shared Zig today | win32 | GTK | macOS |
|---|---|---|---|---|
| IPC routing and replies | `src/apprt/ipc/server.zig`: `Request`, `Verb`, `dispatch(F, ctx, ...)` (comptime handler interface, so a missing verb is a compile error), and the error/success reply builders | uses it (`IpcHandlers.zig:97`) | uses it (`gtk/IpcHandlers.zig:99`) | own copy: `IPCServer.swift` 2,986 lines, `run()` switches on the action string (`:478-509`) |
| IPC verb bodies | `verbs.zig` (1,862 lines): read, send-keys, focus, close, set-state, set-banner, reload, new-window, split, rename and `listSplitNode`, all over a model the frontend supplies (`lookupTerminal`, `lookupTarget`, `nameHolderIn`, `openWindow`, ...) | one-liners into `verbs.*` | one-liners into `verbs.*` | own copy, in Swift |
| `+rearrange`, `+list` walk | `args.validateLayout`, `list.zig` (payload and JSON, hand-matched to `IPCMessage.swift`) | own build (`ipc_rearrange.zig`, `ipc_list.zig`) | own build (`handleRearrange` 4370, `handleList` 4631) | own copy (`RearrangeLayout.swift`, `handleList`) |
| Target lookup, name collision, segments | `target_lookup.zig`, `split_name_collision.zig`, `segments.zig` | shared | shared | Swift mirrors: `TargetLookup.swift`, `SplitNameCollision.swift`, `decodeSendKeysSegments` |
| Split tree | `src/datastruct/split_tree.zig` (3,841 lines, about 45 tests): split, remove, goto, spatial, equalize, resize, zoom, swap, move, insert | `SplitTree(PaneView)` | `SplitTree(Surface)` | own copy: `SplitTree.swift` 1,837 lines, generic over `NSView`, Codable, with stash and tabs |
| Stash, pane-stack layout, min pane size, divider drag | none in `src/`; lives in win32: `pane_stash.zig`, `pane_stack_layout.zig` (port of `PaneLayout.swift`, 225x125 minimum), `split_resize.zig` | owns them | imports win32's `pane_stash.zig` by path; no min-size engine | `SplitTree+Stash.swift`, `+Tabs.swift`, `PaneLayout.swift` |
| Session layout schema | win32's `session_layout.zig` (66 tests), `layout_blobs.zig`, `mac_layout_blob.zig` (reads Mac blobs) | owns it | imports win32's by path (`gtk/SessionLayout.zig:61`) | own schema: `SessionLayoutManifest.swift`, a bare camelCase array, one entry per **tab**, nested tree, no version |
| Restore decisions | win32 pure modules: `restore_pacing`, `restore_pane_verdict`, `restore_frame`, `restore_retry`; GTK `session_layout_rules.zig` | owns them, plus policy mixed into `app_restore_build.zig` | partly its own | own copy, in `SessionLayoutRestore.swift` |
| App to agent layout RPC | `src/remote/connection.zig` behind `ghostty_remote_connection_set_layout/get_layouts` | uses it | does not push blobs (INFERRED) | uses it through the C API |

Two precedents in the tree show the target shape already working:

- **`ghostty_remote_connection_*`** is a whole subsystem (dial, handshake,
  session RPCs, metrics) written once in Zig and called from Swift through
  `include/ghostty.h`. The Mac has never duplicated it, and it has never
  drifted.
- **`ghostty_config_keybinds_json`** is a JSON-out C entry point. It returns a
  `ghostty_string_s` and Swift decodes it. No struct-by-struct C mirror is
  needed.

### Drift this design would have prevented (each found while writing it)

1. **Viewer-pane refusal wording.** Zig says `"{name} is a viewer pane, not a
   terminal"` (`verbs.zig:495`); Swift says `"target '...' is a viewer pane,
   not a terminal"` (`IPCServer.swift` around 1996).
2. **Dead target.** Swift says `target '...' is no longer alive` (`:1991`). GTK
   has its own `pane '...' is no longer alive` in six places
   (`gtk/IpcHandlers.zig:558,654,819,894,934,1930`). Shared Zig says
   `target '...' not found` (`target_lookup.zig:118,123`). A script matching
   one platform's wording breaks on the others.
3. **Invalid direction.** `+split` says `invalid direction: X` on both sides,
   but `+rearrange` says `invalid direction 'X' (expected ...)` (`args.zig:834`,
   `RearrangeLayout.swift:203`).
4. **Keyboard resize.** There are three rules:
   - The Mac pins every other divider and enforces a 225x125 pixel minimum
     (`SplitTree.swift:364,883`).
   - win32 does the same through `split_resize.zig` plus `pane_stack_layout.zig`.
   - GTK calls the shared `resize` (`split_tree.zig:1225`), which scales one
     ratio with no pinning and clamps only to [0,1].

   So GTK can shrink a pane to nothing.
5. **Previous/next focus.** The Mac always wraps (`SplitTree.swift:281-299`).
   The Zig tree has wrapping and non-wrapping variants, and each caller picks
   one.
6. **Restoring a dead session.**
   - The Mac attaches it and shows the exited overlay (`SessionLayoutRestore.swift:345`).
   - win32 opens a fresh shell in its place (`restore_pane_verdict.zig:34,81`).
   - GTK opens a fresh shell, and has no all-dead drop (INFERRED).

   A user restoring the same window sees different results on different machines.
7. **Layout file version.** win32 and GTK write `version: 1` and never read it.
   The Mac file has no version at all and decodes to nothing on any error.

## What moves into `src/` and what stays native

**Moves (pure, `none`-lane tested, one copy):**

- IPC: request parsing, verb argument validation, target resolution, name
  collision, idempotency, every error string, reply JSON. That is `server.zig`
  and `verbs.zig` as they stand, plus `+rearrange` planning and the `+list` walk.
- Split model: the tree, stash, tab groups, the minimum-size layout engine
  (water-fill, stacking, pins), divider-drag ratio math, and focus navigation.
  Every frontend asks the model "what is the new tree", never computes it.
- Session layout: one versioned schema, its serialize/parse, the Mac-blob and
  win32-blob readers, and a **restore plan**. The plan takes the layout and the
  agent roster and returns which windows to build in what order and, per leaf,
  attach/fresh/drop. Liveness probes stay where they are (C API, off the main
  thread); the plan only consumes their answers.

**Stays native, deliberately:**

- The socket or pipe transport and its threading. Mac uses `DispatchSource`
  plus a per-client queue, win32 an accept thread plus `WM_APP_IPC`, GTK an
  accept thread plus `glib.idleAdd`. Each already hops to its UI thread before a
  handler runs. The shared dispatch is called **on the UI thread**, so the
  contract is unchanged and nothing in `src/` needs locks for this.
- Windows, views, `NSView`/HWND/GtkWidget lifetimes, painting, animation,
  drag feedback, focus mechanics, menus.
- Anything whose answer depends on pixels the OS owns (screen geometry, DPI).
  Those arrive in the shared model as inputs (`Metrics`), never as calls.

## The C API surface Swift calls

The rule is **JSON in, JSON out, plus one callback table**. The model is
already JSON-shaped (requests, replies, layout files, blobs), and it is the
shape `ghostty_config_keybinds_json` and the remote-connection list calls
already use. A struct-by-struct C mirror would be a fourth copy of every
type, and the drift would just move into the header.

```c
// A frontend's model, as the shared verbs see it. Every callback runs on the
// UI thread that called ghostty_ipc_dispatch, and every string it returns is
// borrowed until the callback returns.
typedef struct {
  void *userdata;
  // Snapshot of windows/tabs/panes as list-state JSON (the +list shape).
  ghostty_string_s (*snapshot)(void *userdata);
  // Act on the model; each returns a small JSON result or an error string.
  ghostty_string_s (*perform)(void *userdata, const char *op_json);
} ghostty_app_model_s;

// One request in, one reply out (the exact bytes written to the socket).
GHOSTTY_API ghostty_string_s ghostty_ipc_dispatch(
    const ghostty_app_model_s *, const char *request_json);

// Split model: pure functions over a tree whose leaves are pane ids (u64).
GHOSTTY_API ghostty_string_s ghostty_split_apply(
    const char *tree_json, const char *op_json, const char *metrics_json);

// Session layout: one schema, one plan.
GHOSTTY_API ghostty_string_s ghostty_layout_normalize(const char *any_layout_json);
GHOSTTY_API ghostty_string_s ghostty_layout_restore_plan(
    const char *layout_json, const char *roster_json);
```

Why `snapshot` + `perform` rather than one callback per model function. Today
`verbs.zig` takes a comptime model with about a dozen functions
(`lookupTerminal`, `lookupTarget`, `nameHolderIn`, `openWindow`, ...).
Exporting each as a C function pointer would freeze that list into the ABI. A
`perform` op (`{"op":"split","anchor":"<pane id>","direction":"right",...}`)
can grow additively, the same discipline the app-to-agent protocol already
follows. Internally, a `CModel` adapter in `src/apprt/ipc/` implements the
existing comptime interface over the two callbacks, so `verbs.zig` itself does
not change and the win32 and GTK models stay native-speed and untouched.

The split tree crosses the boundary as **pane ids**, never views. Swift keeps
its `[UUID: NSView]` map and asks the model for the new tree. `SplitTree.swift`
becomes a thin decoder of `ghostty_split_apply`'s output. Its Codable form is
already a tree of ids, so the restore path is unaffected.

## Migration order

Each step is behaviour-neutral by construction except where it says it fixes
a drift, and each lands on all three frontends or files the missing half.

1. **Conformance corpus first (T4495).** A directory of request/reply
   fixtures (`test/ipc-conformance/*.json`) covers every verb's happy path,
   each refusal, and each idempotent reuse. It has two runners:
   - a `none`-lane test that drives `verbs.zig` over a scripted fake model;
   - a script that drives a live app over its socket or pipe, so the Mac,
     win32 and GTK builds are judged by the same file.

   This is what "behaviour-neutral" means for every later step. A fixture
   changes only in the commit that intends the change.
2. **Settle the drifted wording (T4496).** The Mac leads, so its strings win
   unless one is wrong. Fix drifts 1-3 in the shared Zig and GTK, and record
   each fixture. A small user-visible fix and the corpus's first real use.
3. **Finish the Zig side (T4497).** Move `+rearrange` planning and the `+list`
   walk out of `ipc_rearrange.zig`/`ipc_list.zig` and GTK's handlers into
   `src/apprt/ipc/`, so the two Zig frontends own only the model. The corpus
   proves it.
4. **Export the dispatch (T4498).** Add `ghostty_app_model_s`,
   `ghostty_ipc_dispatch` and the `CModel` adapter, with a `none`-lane test that
   runs the corpus through the C entry point. The lib lane compiles it for
   Windows, which is the check the Mac seat otherwise finds at its next build.
5. **Mac adopts verb by verb (T4499).** `IPCServer.swift` forwards one verb at
   a time to `ghostty_ipc_dispatch` and deletes its Swift body, in this order:
   - `read`, `send-keys`, `set-state`, `set-banner`: the pure parse and lookup,
     the smallest model surface;
   - `focus`, `close`, `rename`;
   - `split`, `new-window`: they need `perform` with a layout wait;
   - `list`, `rearrange`, `stash`, `restore`.

   `TargetLookup.swift`, `SplitNameCollision.swift` and `RearrangeLayout.swift`
   go when their last caller does. The corpus runs against the Mac socket after
   each verb.
6. **Lift the split-model extras out of win32 (T4500).** Move `pane_stash`,
   `pane_stack_layout` (min-size engine) and the pinned divider math of
   `split_resize` into `src/` beside `split_tree.zig`. GTK then gets the
   minimum and pinning, which fixes drift 4, and stops importing win32 files by
   path. Focus wrap becomes one documented rule (the Mac's: always wrap), which
   fixes drift 5.
7. **Mac adopts the split model (T4501).** Expose `ghostty_split_apply`, then
   make `SplitTree.swift` delegate to it, keeping `SplitTreeTests` and
   `DividerTests` as the regression bar. Tabs move into the shared tree here if
   step 6 did not already need them.
8. **One layout schema (T4502).** Version 2, in `src/`: win32's schema plus the
   Mac-only fields (`surfaceID`, `paneSidebarWindowID`). Reading a version-1
   win32 file and a version-less Mac array are both normalization, which
   `mac_layout_blob.zig` already does for blobs. The reader refuses an unknown
   **newer** version instead of silently decoding nothing, which fixes drift 7.
   The agent stores blobs opaquely (`layout_meta.zig`), so the wire protocol
   does not change. A v2 blob read by an old app is the compatibility case and
   goes through the HELLO capability rule in `docs/claude/sessions.md`.
9. **One restore plan (T4503).** Lift the pure decisions out of
   `app_restore_build.zig`, `restore_pane_verdict.zig`, GTK's
   `session_layout_rules.zig` and `SessionLayoutRestore.swift` into one
   `restore_plan.zig`, and expose `ghostty_layout_restore_plan`. Each frontend
   then only builds what the plan says.
10. **Decide the dead-session rule once (T4504).** Drift 6 is an experience
    difference, not a mechanism one. The Mac leads, so the default is the
    Mac's "attach and show exited". Confirm it against `sessions.md` before
    changing win32 and GTK, because the win32 fresh-shell rule may be
    deliberate.

## How each step is proven

- **IPC steps (1-5):** the conformance corpus, byte-exact replies, on all
  three frontends; plus the existing P1-P3 scripts on Windows.
- **Split steps (6-7):** the existing pure tests move with their code (`none`
  lane), and win32's pane-stack and divider acceptance harnesses stay green.
  On the Mac, `SplitTreeTests`, `DividerTests`, `StashTests` and `TabsTests`
  run unchanged against the delegated model.
- **Layout steps (8-9):** golden files. Every layout file shape in the tree's
  tests (win32 v1, a Mac array, a Mac blob, a v2 file) must normalize to the
  same v2 bytes. The restore plan is table-tested over (layout, roster) pairs.
- **A moved file is a move.** Where a step relocates a module, the commit holds
  only the move and import edits, so review is `git diff -M`.

## What this design deliberately does not do

- **No rewrite of the Mac app.** Swift keeps every view and every animation.
  What it loses is decision code, one verb or one operation at a time, each
  removal judged by a corpus that was green before it.
- **No new language or runtime.** Zig is already the shared language, and the
  C API is already the boundary the Mac links against.
- **No change to the app-to-agent wire protocol.** The layout blob stays
  opaque to the agent; only its contents converge.
- **Not M1.** This is the structural cure, and it runs behind the user-facing
  queue. Each step is P2, except T4496, which fixes visible drift.

## Tasks filed

| Step | Task | Seat |
|---|---|---|
| 1 | T4495 IPC conformance corpus | any |
| 2 | T4496 settle drifted IPC error wording | any |
| 3 | T4497 share `+rearrange` planning and `+list` walk | win |
| 4 | T4498 `ghostty_ipc_dispatch` + `CModel` adapter | win |
| 5 | T4499 Mac IPCServer delegates verbs | mac |
| 6 | T4500 lift stash/min-size/divider math into `src/` | win |
| 7 | T4501 Mac SplitTree delegates to the shared model | mac |
| 8 | T4502 layout schema v2 in `src/` | win |
| 9 | T4503 one restore plan | win |
| 10 | T4504 dead-session restore rule | win |
