//! Viewer-side session-layout manifest — the win32 port of the macOS
//! `SessionLayoutManifest` (`macos/Sources/Features/Remote/
//! SessionLayoutManifest.swift`). This is the LOCAL, same-host restore file
//! the GUI writes so that after a quit / logoff / reboot the next launch can
//! rebuild its windows/tabs/splits and re-ATTACH each pane to the session the
//! local `ghoztty-agent` kept alive (T89d/T89e). It is the app's OWN copy;
//! the agent's crash-durable `layout_meta.zig` blob store is the separate
//! cross-machine path (§5.4/T18) and is not involved here.
//!
//! Layering: like `layout_meta.zig`/`session_meta.zig`/`tab_color.zig`, this
//! module depends on nothing but `std` (+ `builtin` for the debug-file split,
//! and the pure, OS-free `pane_stack_state.zig` for the `pane_stack` schema),
//! so it compiles and unit-tests in every app-runtime lane. The topology WALK
//! that reads live `Window`/`Surface` state lives in `App.zig`
//! (`syncSessionLayout`); this module owns the schema and the bytes on disk.
//! The RESTORE reader (probe → rebuild → ATTACH) is T89f2.
//!
//! ## On-disk shape
//!
//!   {"version":1,"windows":[
//!     {"id":"win-0","uuid":"<uuid>","frame":{"x":..,"y":..,"w":..,"h":..},
//!      "maximized":false,
//!      "title_override":..?,"ipc_name":..?,"active_tab":0,
//!      "tabs":[{"nodes":[{"split":{"layout":"horizontal","ratio":0.5,
//!                                  "left":1,"right":2}},
//!                        {"leaf":{"session_id":"<32hex>","pane_id":"<uuid>",
//!                                 "title":..?,"banner":..?,
//!                                 "working_directory":..?,
//!                                 "stash_index":0?,
//!                                 "pane_tab":{"group":0,"index":1,
//!                                             "active":true?}?}},
//!                        {"leaf":{"session_id":"<32hex>"}}],
//!               "color":"blue"?,"hero_ratio":..?,"title":..?,"active":true,
//!               "pane_stack":{"rows":[{"leaves":[0,1,2],"start":1,"count":1,
//!                                      "shares":[1.0]?}],"recency":[1,0]}?}]}]}
//!
//! Keys are the Zig field names verbatim (snake_case). This file is the win32
//! app's private local-restore state and is never decoded by the macOS app
//! (which keeps its own Application Support manifest), so there is no
//! cross-lineage key-compatibility constraint — only the additive within-win32
//! one below.
//!
//! The split tree is stored FLAT (a `nodes` array, index 0 = root) with child
//! `left`/`right` as indices into that same array — this mirrors the internal
//! `SplitTree(V).nodes` representation exactly, so capture is a 1:1 index copy
//! and restore a 1:1 rebuild, and it sidesteps recursive-pointer JSON. A `Node`
//! is a plain object with two mutually-exclusive optional members (`leaf` /
//! `split`) rather than a tagged union, so the JSON needs no union-tag handling.
//!
//! ## Crash safety
//!
//! `writeAtomic` delegates to `atomic_write.writeChunks`, like
//! `layout_meta.writeAtomic` — safe under concurrent writers to the same path
//! (T183). Every field an older/newer build doesn't know is ignored on read
//! (`ignore_unknown_fields`), and absent optionals fall back — the
//! additive-evolution contract the whole app↔agent boundary follows.

const std = @import("std");
const builtin = @import("builtin");
const agent_lineage = @import("../../remote/agent_lineage.zig");
const Allocator = std.mem.Allocator;
const atomic_write = @import("../../remote/agent/atomic_write.zig");
const layout_writer = @import("layout_writer.zig");
pub const LayoutWriter = layout_writer.LayoutWriter;

/// On-disk schema version. Bumped only on an INCOMPATIBLE change; additive
/// fields (readers tolerate unknown + absent) need no bump.
pub const format_version: u32 = 1;

/// A hard ceiling on the file we will read back. A layout is a handful of
/// windows, each a small split tree of session ids + titles; 8 MiB comfortably
/// holds the agent's 256-session cap worth and rejects an implausibly large
/// file as corrupt rather than reading it into memory.
pub const max_file_bytes: usize = 8 * 1024 * 1024;

/// Per-pane ceiling on an encoded WP-D3 screen snapshot (T109). A 600-row VT
/// repaint of an ordinary pane is a few tens of KiB; a pane full of per-cell SGR
/// at a huge width can be much more. Anything past this is dropped for that pane
/// (it falls back to the full-ring replay) rather than allowed to dominate the file.
pub const screen_snapshot_max_pane_bytes: usize = 256 * 1024;

/// Whole-file ceiling on encoded snapshots, well under `max_file_bytes` so the
/// TOPOLOGY always fits. This is the load-bearing half of the budget: the
/// snapshot is an optimization, but a manifest that grew past `max_file_bytes`
/// would fail to load at all and cost the user every window. Snapshots are
/// therefore taken first-come (tree order) until the budget runs out; the panes
/// that miss out restore exactly as they did before T109.
pub const screen_snapshot_total_bytes: usize = 3 * 1024 * 1024;

/// Tracks encoded-snapshot bytes across ONE capture pass. Pure arithmetic so the
/// none-runtime lane can assert the two ceilings without a live surface.
pub const SnapshotBudget = struct {
    used: usize = 0,

    /// Claim `encoded_len` bytes for one pane's snapshot. True ⇒ the caller may
    /// record it (and the bytes are now spent); false ⇒ the pane is over the
    /// per-pane ceiling or the file budget is exhausted, so it records nothing.
    /// A rejected claim spends nothing, so a single huge pane cannot starve the
    /// smaller ones behind it.
    pub fn take(self: *SnapshotBudget, encoded_len: usize) bool {
        if (encoded_len == 0) return false;
        if (encoded_len > screen_snapshot_max_pane_bytes) return false;
        if (encoded_len > screen_snapshot_total_bytes - self.used) return false;
        self.used += encoded_len;
        return true;
    }
};

/// Outer window rectangle in screen pixels (matches the Mac `Frame`). For a
/// maximized window this is the restored ("normal") rect; `maximized` records
/// that it should come back maximized (T85 parity).
pub const Frame = struct {
    x: i32,
    y: i32,
    w: i32,
    h: i32,
};

/// One split-tree leaf: a terminal or a viewer pane.
/// `session_id` is the agent session to re-ATTACH to on restore (null when the
/// pane was not agent-backed — it restores as an exited pane, tree shape
/// preserved, matching the Mac null-sessionID behavior).
///
/// The four `kind`/`viewer_*` fields describe a VIEWER leaf (T90h, design P12);
/// a terminal leaf leaves all four null, so an ABSENT `kind` means terminal and
/// a manifest written before viewers existed keeps loading unchanged. They are
/// what a viewer restores from — it has no agent session to attach to, so
/// re-opening its location IS its restore:
///
///   * `viewer_location` — where the pane currently IS (it may have navigated
///     away from where it was opened).
///   * `viewer_home_location` — where it was OPENED, the Home button's target.
///     Persisted separately because restore navigates to `viewer_location` and
///     would otherwise silently re-home the pane to wherever it had wandered.
///   * `viewer_origin_directory` — the directory the pane was opened FROM
///     (`--working-directory`, which `+split --view=`/`+new-window --view=`
///     seed with the caller's cwd). This is the worktree-provenance fallback
///     for a pane whose location names no directory of its own — a website or a
///     blank page — so it cannot be re-derived from the location on restore.
///
/// `screen_snapshot` + `screen_snapshot_offset` are the WP-D3 fast re-attach
/// pair (T109): the pane's own structured VT repaint of its screen (base64) and
/// the absolute agent-stream byte offset that repaint reflects. On restore the
/// pane paints the snapshot for an instant, correctly-sized frame and ATTACHes
/// at the offset, so the agent gap-fills only `(offset, S]` instead of replaying
/// its whole retained ring. The ring is a CONCATENATION of segments drawn at
/// different geometries (every attach resize makes conhost append a fresh paint
/// at the new size), so a full-ring replay parsed at any single geometry is
/// faithful only to its own segments — which is the loss this pair removes.
/// Additive and optional in the usual way: a pre-T109 manifest, a viewer leaf, a
/// pane that never produced output, or a snapshot the budget below dropped all
/// decode as null and fall back to the full-ring replay.
///
/// `pane_id` is the pane's stable ghoztty-owned identity (T113) — the value
/// baked into its shell as `$GHOZTTY_PANE_ID`. It MUST round-trip: the
/// re-attached (or agent-RELAUNCHed) process keeps the env it was spawned
/// with, so a restore that generated a fresh id would leave the pane unable to
/// address itself. Additive and optional — a manifest written by a pre-T113
/// build simply has none and its restored panes get fresh ids.
///
/// `banner` is the pane's sticky banner as its raw markdown-subset SOURCE text
/// (T422 — the win32 half of the Mac leaf's `banner`). It is app-side overlay
/// state: it lives in the viewer, not in the PTY, so the agent's replay cannot
/// bring it back and this field is its ONLY way home. Without it every restored
/// pane came up bannerless, and on the agent-restart path the session-interrupted
/// notice then filled the vacant slot — N distinct banners replaced by N copies
/// of one sentence, which is what the user reported. Always null for a viewer
/// leaf (`+set-banner` rejects viewers). Additive and optional in the usual way.
///
/// `working_directory` is the directory the pane's shell was sitting in when it
/// was captured (T752) — the one piece of a pane that decides whether it comes
/// back USEFUL. It matters only on the paths that OPEN a fresh shell rather than
/// re-ATTACH to a living one: the launch-time restore of a leaf whose recorded
/// session is gone, the local-agent in-place recovery of the same, and T611's
/// fresh-session reconnect swap. Without it all three came up in the agent's own
/// default directory while everything else about the pane — its place in the
/// layout, its title, its banner, its name — came back exactly.
///
/// The value is native to the machine that RUNS the pane: for a cross-machine
/// leaf it is a path on the other box (a POSIX path from a Mac or Linux agent),
/// captured from the pane's own OSC 7 reporting, which is precisely what the
/// agent OPEN wants. It must therefore never be reused as a local path. A
/// recorded directory that no longer exists needs no rule here — the agent's
/// spawn already falls back to the user's home (`pty_child.resolveSpawnCwd`,
/// T230) and the local exec path already ignores an unreachable cwd and
/// inherits, so a stale value costs the pane nothing. Always null for a viewer
/// leaf (`viewer_origin_directory` is the viewer's own answer to this
/// question). Additive and optional in the usual way.
///
/// `stash_index` is the pane's place in its tab's stash (T1838, Mac per-leaf
/// `stashIndex`): 0 is the top — the most recently stashed, the one the
/// restore keybind brings back first — and null means the pane was on screen.
/// A stash is part of the LAYOUT, and like the banner it lives nowhere but the
/// app, so without it every stashed pane came back on screen after a restart.
/// Restore re-marks the stashed leaves in this order and then re-establishes
/// the stash invariants (`pane_stash.applyRecorded`), so a manifest whose
/// stash would hide every pane still restores with one visible. Additive and
/// optional in the usual way: an older app ignores it and shows the pane.
pub const Leaf = struct {
    session_id: ?[]const u8 = null,
    title: ?[]const u8 = null,
    working_directory: ?[]const u8 = null,
    ipc_name: ?[]const u8 = null,
    pane_id: ?[]const u8 = null,
    banner: ?[]const u8 = null,
    /// The banner is SHOWN under the pane header (T4274, Mac bdcded341a
    /// `Leaf.bannerShown`): with the header on, a banner stays hidden until
    /// the header's (i) shows it, and that choice survives a relaunch. True
    /// or absent: hidden, which is also every older manifest's reading.
    /// Additive and optional; an older build ignores it.
    banner_shown: ?bool = null,
    kind: ?[]const u8 = null,
    viewer_location: ?[]const u8 = null,
    viewer_home_location: ?[]const u8 = null,
    viewer_origin_directory: ?[]const u8 = null,
    screen_snapshot: ?[]const u8 = null,
    screen_snapshot_offset: ?u64 = null,
    stash_index: ?u32 = null,
    /// `title` was typed by the user ("Change Pane Title…", the sidebar's
    /// rename; T3176, Mac dd77885aa `Leaf.titleSetByUser`), so a restore pins
    /// it again and the shell's own OSC titles do not replace it. True or
    /// absent: a terminal-reported title, and every older manifest, decode as
    /// null and come back on the terminal-reported path, as before.
    title_set_by_user: ?bool = null,
    /// The pane's own background tint (`--color`, `--split-color`, the color
    /// picker, or a split's inherited tint) as `#rrggbb` (T3176, Mac
    /// `Leaf.tint`). Absent is the theme background; an older build ignores it
    /// and restores the pane untinted.
    tint: ?[]const u8 = null,
    /// The shell the pane was explicitly opened on (T3755): the spec a "… with
    /// Shell" pick, Restart Pane with Shell or `--shell=<spec>` with no command
    /// gave it (`pwsh`, `cmd.exe`, `wsl:Ubuntu`, a path). A restore that has to
    /// OPEN a fresh shell for this pane - its session is gone, the agent with
    /// it - opens THIS shell, and a WSL one at the pane's recorded Linux
    /// `working_directory`, instead of the default shell. Absent is the default
    /// shell; an older build ignores it and restores the pane on the default
    /// shell, as before. Windows-local: always null for a viewer leaf and for a
    /// pane in a window on another machine.
    shell: ?[]const u8 = null,
    /// The pane is a TAB sharing its place with other panes (T4306, Mac
    /// 1a796976b1 `Leaf.paneTab`; not the window's own tab strip): its
    /// group among the tab's groups, its place in the group's tab order, and
    /// whether it is the tab on show. Restore re-groups the leaves after the
    /// stash and then re-establishes the tab invariants
    /// (`pane_tabs.applyRecorded`), so a group that is no longer a span, or
    /// has one member left, dissolves with every pane on show. Additive and
    /// optional: an older manifest decodes with none and an older build
    /// ignores it, laying every member out side by side - no pane is lost.
    pane_tab: ?PaneTab = null,

    /// Whether this leaf describes a VIEWER pane. Absent `kind` ⇒ terminal, so
    /// this is also the compatibility rule for a pre-viewer manifest. One
    /// reader for it, rather than an `eql` at every restore site that would
    /// each have to remember which spelling is the viewer one.
    pub fn isViewer(self: Leaf) bool {
        const k = self.kind orelse return false;
        return std.mem.eql(u8, k, kind_viewer);
    }
};

/// A leaf's place in a pane-tab group (`Leaf.pane_tab`). Mac's `PaneTab`:
/// `group` is an index among the tab's groups, oldest first; `index` is the
/// place in the group's tab order; `active` is true for the tab on show and
/// absent otherwise.
pub const PaneTab = struct {
    group: u32,
    index: u32,
    active: ?bool = null,
};

/// The `Leaf.kind` value for a viewer pane. Written by capture, matched by
/// restore; the terminal kind has no spelling at all (absent means terminal).
pub const kind_viewer = "viewer";

/// One split-tree internal node. `layout` is `"horizontal"` / `"vertical"`
/// (the `SplitTree.Split.Layout` tag name); `ratio` is the left/top child's
/// share (the `f16` tree ratio widened to `f32` for JSON); `left`/`right` are
/// indices into the owning `Tab.nodes` array.
pub const Split = struct {
    layout: []const u8,
    ratio: f32,
    left: u16,
    right: u16,
};

/// A flat split-tree node: EXACTLY one of `leaf`/`split` is non-null (capture
/// always sets one). Kept as two optionals rather than a tagged union so the
/// on-disk JSON is a plain object and needs no union-tag handling on read.
pub const Node = struct {
    leaf: ?Leaf = null,
    split: ?Split = null,

    pub fn isLeaf(self: Node) bool {
        return self.leaf != null;
    }
};

/// One tab: its split tree (flat, `nodes[0]` = root; a single-pane tab is one
/// leaf), plus per-tab presentation state (color T72, hero carousel ratio T59,
/// a pinned tab title T92). `active` marks the tab that was frontmost.
///
/// `uuid` is the tab's stable identity ACROSS runs (T1048), the tab-level
/// analogue of `Window.uuid`: generated once when the tab is created and
/// re-adopted by every restore, so in-place recovery can pair a captured tab
/// with the live one it actually came from instead of counting positions.
/// Additive and optional — a manifest written by a pre-T1048 build has none,
/// and a tab without one simply never pairs (see `pairTabs`), which is the
/// conservative half of that failure rather than the destructive one.
pub const Tab = struct {
    nodes: []const Node = &.{},
    uuid: ?[]const u8 = null,
    color: ?[]const u8 = null,
    hero_ratio: ?f32 = null,
    title: ?[]const u8 = null,
    active: bool = false,
    /// The rows the user collapsed into blades in this tab, and its focus
    /// history (T3126, Mac a7fe3e9f8 `paneStack`), by leaf position in screen
    /// order - see `pane_stack_state.Persisted`. Additive: absent in an older
    /// manifest (every row lays out side by side, as it always did), and an
    /// older build ignores it.
    pane_stack: ?PaneStack = null,
};

/// A tab's saved stack state. Owned by the pure stacking module, which is
/// what reads and writes it; spelled here because this file owns the bytes.
pub const PaneStack = @import("pane_stack_state.zig").Persisted;

/// One window: outer placement, the window-level title pin (T92), its IPC name
/// (`+new-window --target`), the active tab index, and its tabs in order.
///
/// `id` identifies the window WITHIN one file: the IPC name when it has one,
/// else `win-{index}`. It is deliberately NOT stable across app runs — the
/// auto IPC name (`window-N`) and the index both restart per process — so it
/// may only ever be used to tell this file's windows apart.
///
/// `uuid` is the window's stable identity ACROSS runs (T338): generated once
/// when the window is created and re-adopted by every restore, so a key derived
/// from it still names the same window after a quit, a crash, or a rebuild.
/// That is what the agent-side layout blob is keyed on — with `id` as the key,
/// the relaunched app's blank startup window took the dead run's key and
/// silently overwrote the topology "Restore All" exists to read. Additive and
/// optional: a manifest written by a pre-T338 build has none, and the reader
/// falls back to `id` exactly as before.
pub const Window = struct {
    id: []const u8,
    uuid: ?[]const u8 = null,
    frame: ?Frame = null,
    /// Height in pixels of the PRIMARY display of the machine that captured
    /// `frame` (T623). This is the one number a cross-lineage reader needs to
    /// convert the frame's vertical origin between conventions: Cocoa measures
    /// y UP from the bottom-left of the primary screen, win32 DOWN from its
    /// top-left, and the flip about the primary's full frame —
    /// `y' = primary_screen_height - y - h` — is exact for every monitor in
    /// the arrangement and is its own inverse, so the same formula serves both
    /// directions. The work-area height would NOT do: the global coordinate
    /// spaces are anchored at the primary's full frame, and a work-area flip
    /// is off by the menubar/taskbar. Additive: absent in older blobs, and a
    /// reader without it passes the origin through unconverted (the pre-T623
    /// vertically-mirrored fallback). Mac's spelling is `primaryScreenHeight`.
    primary_screen_height: ?i32 = null,
    /// The DPI of the monitor `frame` was captured on (T1971). `frame` is in
    /// physical pixels, and over Remote Desktop the same machine can be 100%
    /// from one connection and 200% from the next, so a restore converts the
    /// size from this DPI to the one the window lands on. Additive: absent in
    /// older manifests, and a reader without it replays the frame unscaled, as
    /// before. A Mac blob never carries it, but its frame is in points, so the
    /// translation sets 96 here (T1979, `mac_layout_blob.mac_points_dpi`).
    frame_dpi: ?u32 = null,
    maximized: bool = false,
    title_override: ?[]const u8 = null,
    /// `title_override` was typed by the user, so `+rename` leaves it (T2404,
    /// Mac `windowTitleSetByUser`). True or absent: a script's title, and
    /// every older manifest, decode as a script's.
    title_set_by_user: ?bool = null,
    ipc_name: ?[]const u8 = null,
    active_tab: u32 = 0,
    tabs: []const Tab = &.{},
    /// The window's own gradient (T1832), as its seed: set by
    /// `+new-window --color=random` or a window opened by hand, in the
    /// elevated pane style. The palette is derived from it per theme at paint
    /// time, so the seed is all a restore needs. Additive: absent is the
    /// default ocean desk, and an older build ignores it. Mac's spelling is
    /// `deskVariant: {seed}`.
    desk_variant: ?u64 = null,
    /// The pane sidebar's pin (flat panel vs mini rail) and hidden flags
    /// (T1847). Additive: absent in a manifest written before them, and the
    /// restore then leaves the window on the new-window defaults. Mac's
    /// spellings are `paneSidebarPinned` / `paneSidebarHidden`.
    pane_sidebar_pinned: ?bool = null,
    pane_sidebar_hidden: ?bool = null,
    /// The pane sidebar's own list order (T2302): stable pane ids, only
    /// panes the window held at capture. Additive: absent until the first
    /// reorder, and an older build ignores it. Mac's spelling is
    /// `paneSidebarOrder`.
    pane_sidebar_order: ?[]const []const u8 = null,
    /// When this window was last brought to the front, in ms since the epoch
    /// (T1163, D102): a launch restores the most recent one first and the
    /// rest one at a time behind it (`restore_pacing.order`). Additive:
    /// absent in an older manifest or a Mac blob, and such a window keeps its
    /// listed position after every stamped one.
    last_focused_ms: ?i64 = null,
    /// The window that was in front when this was written (T3137, Mac
    /// 3f772a2f0 `Entry.frontmost`): a restore brings it back in front - the
    /// first window a launch builds here, the last one Mac builds. True or
    /// absent: an older manifest restores by `last_focused_ms`, as before.
    frontmost: ?bool = null,
};

/// The whole file. `windows` is a present (possibly empty) array so a reader
/// distinguishes "no windows to restore" from a corrupt/absent file.
pub const File = struct {
    version: u32 = format_version,
    windows: []const Window = &.{},

    /// How many PANES this manifest describes — every leaf in every tab of
    /// every window, terminals and viewers alike.
    ///
    /// The cost of a capture scales with this number and with nothing else in
    /// the file (T412), so it is what a cost sample has to be read against: 3
    /// ms is fine for eight panes and alarming for one.
    pub fn paneCount(self: File) usize {
        var n: usize = 0;
        for (self.windows) |win| {
            for (win.tabs) |tab| {
                for (tab.nodes) |node| if (node.isLeaf()) {
                    n += 1;
                };
            }
        }
        return n;
    }
};

/// Set `frontmost` on the most recently activated window (T3137) - Mac's
/// `isMainWindow || lastMain`, in the stamp win32 already keeps. Ties keep the
/// first listed; no stamp anywhere marks nothing (no window was ever in front).
pub fn markFrontmost(windows: []Window) void {
    var best: ?usize = null;
    for (windows, 0..) |*w, i| {
        w.frontmost = null;
        const s = w.last_focused_ms orelse continue;
        if (best == null or s > windows[best.?].last_focused_ms.?) best = i;
    }
    if (best) |b| windows[b].frontmost = true;
}

/// `markFrontmost`, except that in single-window mode the window in front is
/// the workspace ON SHOW (T3187, Mac `Entry.frontmost`: "the workspace on
/// show, or in separate mode the main window"). A switch inside the one
/// window activates nothing, so the focus stamps alone can name a workspace
/// that is parked. `on_show` is its index in `windows`; null (separate mode,
/// or it was not captured) falls back to the stamps.
pub fn markFrontmostOnShow(windows: []Window, on_show: ?usize) void {
    const i = on_show orelse return markFrontmost(windows);
    if (i >= windows.len) return markFrontmost(windows);
    for (windows) |*w| w.frontmost = null;
    windows[i].frontmost = true;
}

/// One tab of `win` as a window of its own (T3187): single-window mode has no
/// tabs (T3182), so a saved window's tabs come back as workspaces of their own
/// (Mac: "in single mode tab-group siblings come back as workspaces of their
/// own"). `ti` must be in range. The entry's ACTIVE tab keeps the window's
/// identity (layout key, target name, title pin, gradient, sidebar order, focus
/// stamp and front mark); every other tab is a new workspace with only its
/// frame and its own tab - the tab keeps its tab-level identity either way.
pub fn tabAsWindow(win: Window, ti: usize) Window {
    std.debug.assert(ti < win.tabs.len);
    var out = win;
    out.tabs = win.tabs[ti .. ti + 1];
    out.active_tab = 0;
    if (ti == activeTabIndex(win)) return out;
    out.uuid = null;
    out.ipc_name = null;
    out.title_override = null;
    out.title_set_by_user = null;
    out.desk_variant = null;
    out.pane_sidebar_order = null;
    out.last_focused_ms = null;
    out.frontmost = null;
    return out;
}

/// `win.active_tab`, clamped into its tabs (0 for a window with none).
pub fn activeTabIndex(win: Window) usize {
    if (win.tabs.len == 0) return 0;
    return @min(@as(usize, win.active_tab), win.tabs.len - 1);
}

/// Whether `w` was the window in front when it was written (T3137).
pub fn isFront(w: Window) bool {
    return w.frontmost orelse false;
}

/// A parsed file whose backing memory (including every string) is owned by the
/// embedded arena; `deinit()` frees it all.
pub const Parsed = std.json.Parsed(File);

/// Drop absent optionals from the output so the file stays small and an older
/// build never sees a `null` where it expects a value — the additive-evolution
/// contract (readers tolerate both unknown and absent fields).
const stringify_opts: std.json.Stringify.Options = .{
    .emit_null_optional_fields = false,
};

/// Serialize `file` into the on-disk JSON body. Caller frees.
pub fn serialize(alloc: Allocator, file: File) ![]u8 {
    return std.json.Stringify.valueAlloc(alloc, file, stringify_opts);
}

/// Parse an on-disk body. The returned `Parsed` owns its strings; caller
/// `deinit`s it. Unknown fields are ignored (newer/older interop). Strings are
/// copied into the arena (`alloc_always`) so the file buffer can be freed
/// immediately.
pub fn parse(alloc: Allocator, bytes: []const u8) !Parsed {
    return std.json.parseFromSlice(File, alloc, bytes, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    });
}

/// Atomically write `bytes` to `path` (creating parent directories as
/// needed). Mirrors `layout_meta.writeAtomic`: concurrent writers to the same
/// path are safe — see `atomic_write` (T183).
pub fn writeAtomic(alloc: Allocator, path: []const u8, bytes: []const u8) !void {
    try atomic_write.writeChunks(alloc, path, &.{bytes}, .{});
}

/// Load + parse the file at `path`. Returns null when ABSENT (normal — a first
/// start, or persistence was off). Any other I/O or parse failure propagates.
/// Caller `deinit`s a non-null result.
pub fn load(alloc: Allocator, path: []const u8) !?Parsed {
    const bytes = std.fs.cwd().readFileAlloc(alloc, path, max_file_bytes) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    defer alloc.free(bytes);
    return try parse(alloc, bytes);
}

/// Resolve `%LOCALAPPDATA%\ghoztty\session-layout[-debug][-<lineage>].json`.
/// Caller frees. Null when `%LOCALAPPDATA%` is unset (never on a real Windows
/// session) or the join fails. Debug builds get their own file — the same
/// coexistence pattern as the debug IPC pipe and `window_memory` — so test/dev
/// never clobbers the release app's restore state.
///
/// T691: and a `GHOZTTY_AGENT_INSTANCE` lineage gets its own file again, for
/// the same reason its agent state dir does. The manifest is the OTHER thing a
/// launch restores from, so leaving it lineage-blind left two sandboxes sharing
/// one restore state: the second one's clean-slate delete would throw away the
/// windows the first is still describing. Unset — every production run —
/// reproduces both legacy names byte for byte.
pub fn layoutPath(alloc: Allocator) ?[]u8 {
    const dir = std.process.getEnvVarOwned(alloc, "LOCALAPPDATA") catch return null;
    defer alloc.free(dir);
    const stem = if (builtin.mode == .Debug)
        "session-layout-debug"
    else
        "session-layout";

    var lineage_buf: [agent_lineage.max_len]u8 = undefined;
    const lineage = agent_lineage.fromEnv(&lineage_buf);

    var stem_buf: [64]u8 = undefined;
    const full_stem = agent_lineage.appendSuffix(&stem_buf, stem, lineage) catch stem;

    var name_buf: [80]u8 = undefined;
    const name = std.fmt.bufPrint(&name_buf, "{s}.json", .{full_stem}) catch return null;
    return std.fs.path.join(alloc, &.{ dir, "ghoztty", name }) catch null;
}

/// The identity of a manifest body, for "has anything actually changed since I
/// last wrote?" (T922). `null` is "nothing written yet / unknown"; `deleted` is
/// the empty-window-set case `write` spells as a file delete, kept distinct so
/// it can never collide with a real body's hash.
pub const BodyId = union(enum) {
    deleted,
    hash: u64,

    pub fn eql(self: BodyId, other: BodyId) bool {
        return switch (self) {
            .deleted => other == .deleted,
            .hash => |h| switch (other) {
                .deleted => false,
                .hash => |o| h == o,
            },
        };
    }
};

fn hashBody(body: []const u8) BodyId {
    return .{ .hash = std.hash.Wyhash.hash(0, body) };
}

/// The identity `writeIfChanged` would compare for `file`, without touching the
/// disk — the same derivation, so a test can assert what the skip rule sees.
/// Null only when the body could not be serialized.
pub fn bodyId(alloc: Allocator, file: File) ?BodyId {
    if (file.windows.len == 0) return .deleted;
    const body = serialize(alloc, file) catch return null;
    defer alloc.free(body);
    return hashBody(body);
}

/// Best-effort persist of `file` to the default path — SKIPPED when the bytes
/// would be identical to the last ones this process wrote (`prev`, updated in
/// place). Returns true when the disk was actually touched. Failures are
/// swallowed: the manifest is a convenience, never worth an error dialog
/// (window_memory parity). An empty window set deletes the file rather than
/// leaving a stale one that would restore nothing (Mac `saveLocked` parity).
///
/// Why the skip (T922): the manifest carries each pane's persisted SCREEN, and
/// a screen goes stale the moment the pane prints anything — so `App` now
/// re-captures it on a timer rather than only when the window/tab/split topology
/// mutates. Some of those captures find nothing new, and an atomic write for a
/// byte-identical body is pure churn: a rename over the user's manifest, on a
/// loop, forever. Serializing is the expensive half and happens either way, so
/// the comparison is made on the serialized body rather than by asking the
/// topology whether it changed — which is also the only version that catches "a
/// pane repainted itself back to what it already looked like".
///
/// T3106: with a `writer`, the disk half (the atomic write's fsync and its
/// rename retry, or the delete) is QUEUED to the writer's thread and this
/// returns once it is queued; true then means "queued", and `prev` records what
/// was SUBMITTED. Only a write that landed may be remembered, so a job the
/// writer reports as failed (`takeFailure`) clears `prev` first, and this
/// capture rewrites rather than skipping a body that never reached disk.
/// Without a writer it is the synchronous pre-T3106 path.
pub fn writeIfChanged(alloc: Allocator, file: File, prev: *?BodyId, writer: ?*LayoutWriter) bool {
    if (writer) |w| if (w.takeFailure()) {
        prev.* = null;
    };
    const path = layoutPath(alloc) orelse return false;

    if (file.windows.len == 0) {
        if (prev.*) |p| if (p.eql(.deleted)) {
            alloc.free(path);
            return false;
        };
        prev.* = .deleted;
        if (writer) |w| {
            w.submit(.{ .path = path, .body = null });
            return true;
        }
        defer alloc.free(path);
        std.fs.cwd().deleteFile(path) catch {};
        return true;
    }

    const body = serialize(alloc, file) catch {
        alloc.free(path);
        return false;
    };
    const id = hashBody(body);
    if (prev.*) |p| if (p.eql(id)) {
        alloc.free(path);
        alloc.free(body);
        return false;
    };
    if (writer) |w| {
        // The writer frees both, after the write (or when a newer body
        // supersedes this one unwritten).
        w.submit(.{ .path = path, .body = body });
        prev.* = id;
        return true;
    }
    defer alloc.free(path);
    defer alloc.free(body);
    // Only a write that LANDED may be remembered: recording the hash of a body
    // that failed to reach disk would make every later tick skip it as
    // "already written", and the manifest would stay at whatever the last
    // successful write left there.
    writeAtomic(alloc, path, body) catch return false;
    prev.* = id;
    return true;
}

/// The production `layout_writer.Sink` (T3106): publish the job's body
/// atomically, or delete the file when it carries none. Runs on the writer
/// thread. A delete of a file that is already gone has landed.
pub fn persistJob(alloc: Allocator, job: layout_writer.Job) bool {
    if (job.body) |body| {
        writeAtomic(alloc, job.path, body) catch |err| {
            std.log.scoped(.session_layout).warn("session-layout write failed err={}", .{err});
            return false;
        };
        return true;
    }
    std.fs.cwd().deleteFile(job.path) catch |err| switch (err) {
        error.FileNotFound => {},
        else => return false,
    };
    return true;
}

/// Delete the manifest (persistence turned off, or nothing to restore).
/// Best-effort; a missing file is success. With a `writer` the delete is
/// queued behind any write still pending (T3106), so an older write can never
/// land after it and resurrect the file.
pub fn clear(alloc: Allocator, writer: ?*LayoutWriter) void {
    const path = layoutPath(alloc) orelse return;
    if (writer) |w| {
        w.submit(.{ .path = path, .body = null });
        return;
    }
    defer alloc.free(path);
    std.fs.cwd().deleteFile(path) catch {};
}

/// The stable key a window is stored and matched under: its cross-run `uuid`
/// (T338), falling back to the within-file `id` for a manifest or blob written
/// by a pre-T338 build. This is the SAME derivation `App.pushLayoutBlobs` uses
/// for the agent-side key, which is what lets the two sides be unioned at all.
pub fn windowKey(win: Window) []const u8 {
    return win.uuid orelse win.id;
}

/// Pair a LIVE window walk against a CAPTURED one by identity (T343).
///
/// `live_keys` holds one key per live window in walk order (`Window.layoutUuid`
/// on the win32 side); the result holds one entry per live window: the index of
/// the captured window that window owns, or `null` when the capture has none —
/// a window born after the capture, or one the capture's own filter skipped (a
/// quick terminal, a cross-machine window, a window with no tabs). `null` is
/// always the safe answer: the caller leaves that window alone.
///
/// Every captured entry is handed out AT MOST ONCE, so even a duplicated key
/// cannot make two live windows rebuild from the same topology — the second is
/// skipped, which is the conservative half of that failure rather than the
/// destructive one.
///
/// This replaces the positional join in-place recovery used to do, which was
/// correct only while a hand-copy of `captureSessionLayout`'s skip rule stayed
/// in step with the original AND no window closed in between (the capture is
/// followed by a re-dial that can block for seconds). Either drift silently
/// paired a window with ANOTHER window's captured tree, and nothing asserted.
pub fn pairWindows(
    alloc: Allocator,
    captured: []const Window,
    live_keys: []const []const u8,
) ![]const ?usize {
    const keys = try alloc.alloc([]const u8, captured.len);
    defer alloc.free(keys);
    for (captured, 0..) |cap, ci| keys[ci] = windowKey(cap);
    return pairByKey(alloc, keys, live_keys);
}

/// The stable key a tab is matched under: its cross-run `uuid` (T1048), or the
/// empty string for a tab captured by a pre-T1048 build, which never matches.
pub fn tabKey(tab: Tab) []const u8 {
    return tab.uuid orelse "";
}

/// Pair a LIVE tab walk against a CAPTURED one by identity (T1048) — the
/// tab-level analogue of `pairWindows`, and for the same reason one level down.
///
/// In-place recovery used to hand `captured.tabs[i]` to live tab `i`, which is
/// correct only while the window's tab list has not moved since the capture —
/// and the capture is followed by a re-dial that can block for seconds. A tab
/// closed, inserted or dragged in that gap shifts every later tab, and each one
/// was then rebuilt from its NEIGHBOUR's tree: its sessions re-ATTACHed into
/// the wrong panes. `rebuildTabInPlace`'s correspondence check cannot catch it,
/// because it compares node SHAPES — and two single-pane tabs, the common case,
/// have the same shape.
///
/// `live_keys` holds one key per live tab in walk order (`Window.tabUuid`); the
/// result holds one entry per live tab: the index of the captured tab it owns,
/// or `null` when the capture has none. `null` is always the safe answer — the
/// caller leaves that tab alone, keeping its current panes rather than
/// replacing them with somebody else's.
pub fn pairTabs(
    alloc: Allocator,
    captured: []const Tab,
    live_keys: []const []const u8,
) ![]const ?usize {
    const keys = try alloc.alloc([]const u8, captured.len);
    defer alloc.free(keys);
    for (captured, 0..) |cap, ci| keys[ci] = tabKey(cap);
    return pairByKey(alloc, keys, live_keys);
}

/// The stable key a split-tree node is matched under: a leaf's recorded
/// `pane_id` (T113), or the empty string — which never matches — for a split
/// node and for a leaf captured while its OPEN was still in flight.
pub fn leafKey(node: Node) []const u8 {
    const lf = node.leaf orelse return "";
    return lf.pane_id orelse "";
}

/// Pair a LIVE tab's node walk against its CAPTURED one by pane identity
/// (T1071) — the last level of the T343/T1048 class.
///
/// In-place recovery used to hand `captured.nodes[i]` to live node `i`, licensed
/// only by a node-SHAPE comparison. Two leaves swapped in an otherwise identical
/// tree (ctrl+shift+arrow, a drag, a shape-preserving `+rearrange`) pass that
/// check, so each pane was re-ATTACHed to the other one's session. The pane id
/// is the identity that travels with the pane through any such move.
///
/// `live_keys` holds one key per LIVE node in node-array order (the pane id for
/// a leaf, `""` for a split); the result holds one entry per live node: the
/// index of the captured node it owns, or `null` — split nodes, panes born after
/// the capture, and id-less captured leaves alike — which the caller leaves
/// alone.
pub fn pairLeaves(
    alloc: Allocator,
    captured: []const Node,
    live_keys: []const []const u8,
) ![]const ?usize {
    const keys = try alloc.alloc([]const u8, captured.len);
    defer alloc.free(keys);
    for (captured, 0..) |cap, ci| keys[ci] = leafKey(cap);
    return pairByKey(alloc, keys, live_keys);
}

/// The join both pairings are: first unused captured entry whose key matches,
/// else `null`.
///
/// Every captured entry is handed out AT MOST ONCE, so even a duplicated key
/// cannot make two live entries rebuild from the same topology — the second is
/// skipped, which is the conservative half of that failure rather than the
/// destructive one. An EMPTY key never matches anything, on either side: it is
/// how "this entry has no identity to key on" is spelled (a pre-T1048 captured
/// tab), and pairing on it would be the positional guess this replaces.
fn pairByKey(
    alloc: Allocator,
    captured_keys: []const []const u8,
    live_keys: []const []const u8,
) ![]const ?usize {
    const out = try alloc.alloc(?usize, live_keys.len);
    errdefer alloc.free(out);

    const used = try alloc.alloc(bool, captured_keys.len);
    defer alloc.free(used);
    @memset(used, false);

    for (live_keys, 0..) |key, li| {
        out[li] = null;
        if (key.len == 0) continue;
        for (captured_keys, 0..) |cap, ci| {
            if (used[ci]) continue;
            if (cap.len == 0) continue;
            if (!std.mem.eql(u8, cap, key)) continue;
            used[ci] = true;
            out[li] = ci;
            break;
        }
    }
    return out;
}

/// The result of `reconcile`: the restore set, plus how many of its entries came
/// from the AGENT alone. `adopted > 0` is the signal that the local manifest has
/// fallen behind and needs re-writing once the windows are live.
pub const Reconciled = struct {
    /// Local entries first (in file order), then the agent-only ones. Every
    /// `Window` — and every string in it — is BORROWED from the inputs; only the
    /// outer slice is allocated, and the caller frees it.
    windows: []const Window,
    adopted: usize,

    /// The agent-only entries — the ones `reconcile` ADOPTED — which are the
    /// tail of `windows` by construction.
    pub fn adoptedWindows(self: Reconciled) []const Window {
        return self.windows[self.windows.len - self.adopted ..];
    }
};

/// Union the app-local manifest with the layouts the AGENT holds (T194, Mac's
/// `reconcileLayoutEntries`). Pure, so it unit-tests in every app-runtime lane.
///
/// Why this exists: after an app CRASH the local manifest can REGRESS — a
/// relaunch that rebuilt nothing then overwrote it with the one blank window it
/// did open — while the ever-running agent still holds a blob for every window
/// whose PTYs are alive. Restoring from the local file alone loses those windows
/// permanently even though nothing about them actually died.
///
/// Two rules decide the union:
///
///   * **Local wins on key collision.** After a crash the local entry can only
///     be the fresher of the two: it is rewritten on every layout mutation,
///     whereas the agent's copy is a mirror of that same file. Keeping local
///     also keeps the WP-D3 screen snapshots, which are stripped out of a blob
///     on purpose (`layout_blobs.serializeWindow`).
///   * **An agent window whose session is already claimed is dropped**, even
///     when its key is new. One leaf is enough — the same "a window is restored
///     as a unit" rule `App.windowIsOpenOn` applies — because the agent rebinds
///     a session to the NEWEST attach, so restoring two windows over one session
///     would blank the first to make a copy of it.
pub fn reconcile(
    alloc: Allocator,
    local: []const Window,
    agent: []const Window,
) Allocator.Error!Reconciled {
    var out: std.ArrayList(Window) = .empty;
    errdefer out.deinit(alloc);

    var keys: std.StringHashMapUnmanaged(void) = .empty;
    defer keys.deinit(alloc);
    var claimed: std.StringHashMapUnmanaged(void) = .empty;
    defer claimed.deinit(alloc);

    for (local) |win| {
        const gop = try keys.getOrPut(alloc, windowKey(win));
        // A duplicate key within one file is malformed, not a second window.
        if (gop.found_existing) continue;
        try out.append(alloc, win);
        try claimSessions(alloc, &claimed, win);
    }

    var adopted: usize = 0;
    for (agent) |win| {
        const gop = try keys.getOrPut(alloc, windowKey(win));
        if (gop.found_existing) continue;
        if (sessionsClaimed(&claimed, win)) continue;
        try out.append(alloc, win);
        try claimSessions(alloc, &claimed, win);
        adopted += 1;
    }

    return .{ .windows = try out.toOwnedSlice(alloc), .adopted = adopted };
}

/// Whether an agent-held window is ALREADY on this instance's screen (T1002),
/// so rebuilding it would put the same window up twice.
///
/// Asked by the DEFERRED restore about the windows only the agent remembers,
/// and by the LAUNCH pass whenever a launch command's window already exists
/// (T2842 - `appendNotShownHere`): that window is created before restore
/// (T406), and its own layout sync can mirror it into the agent's store before
/// the pull reads it back. The deferred pass runs up to a minute later, by which time this
/// process has a startup window, anything the user opened since, and a blob in
/// the agent's store for each of them (`pushLayoutBlobs` mirrors every live
/// window under its uuid). Two ways the agent's copy can be one of ours:
///
///   * its KEY is a live window's `layout_uuid` — our own mirror, read back;
///   * it names a SESSION a live pane of ours is showing — the same shell under
///     another key, which the agent would hand to whichever pane attached last
///     (T703), taking it from the one the user is looking at (T1684).
///
/// Either one means "leave it alone". Neither is a verdict about the window's
/// future, so the caller does not carry it forward either.
pub fn shownHere(
    win: Window,
    live_keys: *const std.StringHashMapUnmanaged(void),
    live_sessions: *const std.StringHashMapUnmanaged(void),
) bool {
    if (live_keys.contains(windowKey(win))) return true;
    return sessionsClaimed(live_sessions, win);
}

/// Append to `out` every window of `windows` that is NOT `shownHere`, and
/// return how many were appended (T2842). `out` borrows from `windows`.
pub fn appendNotShownHere(
    alloc: Allocator,
    windows: []const Window,
    live_keys: *const std.StringHashMapUnmanaged(void),
    live_sessions: *const std.StringHashMapUnmanaged(void),
    out: *std.ArrayList(Window),
) Allocator.Error!usize {
    var kept: usize = 0;
    for (windows) |win| {
        if (shownHere(win, live_keys, live_sessions)) continue;
        try out.append(alloc, win);
        kept += 1;
    }
    return kept;
}

/// The persisted IPC name (a window target or a pane name) a restored window
/// may re-adopt, or null when it must take a fresh one (T1883; Mac's
/// `restoredWindowName`, main 1342e7af5). Only a LOCAL restore — this box's
/// own agent — re-adopts: a cross-machine rebuild's names belong to the other
/// machine's IPC namespace, so the window mints `window-N` the way the Mac's
/// does. An empty name is no name (T896). Whether a live window already holds
/// the name is decided at registration (`Window.init`'s claim loop), which is
/// also what the pane's baked `GHOZTTY_WINDOW_NAME` reads, so a held name can
/// never be baked into a second window's panes.
pub fn adoptableName(persisted: ?[]const u8, local: bool) ?[]const u8 {
    if (!local) return null;
    const n = persisted orelse return null;
    return if (n.len == 0) null else n;
}

/// The IPC name worth recording for a pane (T1410): null when the only name it
/// holds is its OWN pane id. `+list` registers every unnamed pane under its id
/// so the value it prints is immediately a usable target, and that fallback is
/// not a name anybody gave the pane: persisted, a restore registered the OLD id
/// as a name on whatever pane came back in that slot - so a pane that had to
/// take a fresh id (a viewer before T591, a terminal whose session went to
/// another pane under T1687) still answered to the dead one, and `--target=` a
/// pane that no longer exists reported success. The id needs no name to be
/// addressed anyway: the registry falls back to matching pane ids.
pub fn paneNameToRecord(name: ?[]const u8, pane_id: ?[]const u8) ?[]const u8 {
    const n = name orelse return null;
    if (n.len == 0) return null;
    if (pane_id) |id| if (std.mem.eql(u8, n, id)) return null;
    return n;
}

/// The pane name a restored LEAF may re-adopt: `adoptableName`, minus the
/// `+list` fallback a manifest written before T1410 recorded as a name.
pub fn leafAdoptableName(leaf: Leaf, local: bool) ?[]const u8 {
    return paneNameToRecord(adoptableName(leaf.ipc_name, local), leaf.pane_id);
}

test "T1410: a pane's own id is not a name worth recording" {
    const id = "5B5CE0A5-EB57-4D62-9CD5-DFC398166CFF";
    try std.testing.expect(paneNameToRecord(id, id) == null);
    try std.testing.expectEqualStrings("docs", paneNameToRecord("docs", id).?);
    // Another pane's id is not this pane's fallback; it is kept as given.
    try std.testing.expectEqualStrings(
        "80882750-1A76-4A37-AB49-190F9B7D43BD",
        paneNameToRecord("80882750-1A76-4A37-AB49-190F9B7D43BD", id).?,
    );
    try std.testing.expect(paneNameToRecord(null, id) == null);
    try std.testing.expect(paneNameToRecord("", id) == null);
    try std.testing.expectEqualStrings("docs", paneNameToRecord("docs", null).?);
}

test "T1410: a restore never re-adopts a recorded fallback id as a name" {
    const id = "5B5CE0A5-EB57-4D62-9CD5-DFC398166CFF";
    // A pre-T1410 manifest: the fallback was persisted as the name.
    try std.testing.expect(leafAdoptableName(.{ .pane_id = id, .ipc_name = id }, true) == null);
    // A real name still comes back, locally only (T1883).
    try std.testing.expectEqualStrings("docs", leafAdoptableName(.{ .pane_id = id, .ipc_name = "docs" }, true).?);
    try std.testing.expect(leafAdoptableName(.{ .pane_id = id, .ipc_name = "docs" }, false) == null);
}

test "T1883: only a local restore re-adopts a persisted name" {
    try std.testing.expectEqualStrings("dev", adoptableName("dev", true).?);
    try std.testing.expect(adoptableName("dev", false) == null);
    try std.testing.expect(adoptableName("", true) == null);
    try std.testing.expect(adoptableName(null, true) == null);
}

/// Record every session id `win` references as spoken for.
fn claimSessions(
    alloc: Allocator,
    claimed: *std.StringHashMapUnmanaged(void),
    win: Window,
) Allocator.Error!void {
    for (win.tabs) |tab| {
        for (tab.nodes) |node| {
            const leaf = node.leaf orelse continue;
            const sid = leaf.session_id orelse continue;
            if (sid.len == 0) continue;
            try claimed.put(alloc, sid, {});
        }
    }
}

/// Carry unrestored manifest windows forward through a wholesale rewrite
/// (T590). win32 regenerates the manifest from the LIVE topology on every sync,
/// so a launch that could not restore a window — the agent was unspawnable, or
/// the liveness probe never landed — used to erase its only surviving record
/// the moment the blank startup window's first sync fired. macOS keeps such
/// entries untouched for the next launch ("local agent unreachable; keeping N
/// manifest entries", `SessionLayoutRestore.swift`); this is that rule
/// translated to the wholesale-rewrite model: the capture is extended with the
/// on-disk entries for every key in `carried`.
///
/// `carried` is the set of window keys (`windowKey`) the launch restore SKIPPED
/// without a positive adjudication — never a window the agent answered about
/// and disowned, which stays dropped so the manifest cannot become immortal.
/// Two rules:
///
///   * **A live key adjudicates.** A carried key that appears in `live` came
///     back (a later Restore All, an adoption) — it is removed from `carried`
///     (its gpa-owned key freed) and its future is the live capture's business.
///   * **The rest ride along.** Every `manifest` window whose key is still in
///     `carried` is appended after the live windows, strings borrowed from the
///     caller's parsed manifest (which must outlive the returned slice).
///
/// Returns `live` itself when there is nothing to carry, else a new slice
/// allocated with `arena`. Pure aside from the `carried` upkeep, so it
/// unit-tests in every app-runtime lane.
pub fn mergeCarried(
    arena: Allocator,
    gpa: Allocator,
    live: []const Window,
    manifest: []const Window,
    carried: *std.StringHashMapUnmanaged(void),
) Allocator.Error![]const Window {
    if (carried.count() == 0) return live;

    for (live) |win| {
        if (carried.fetchRemove(windowKey(win))) |kv| gpa.free(kv.key);
    }
    if (carried.count() == 0) return live;

    // T1684: a session adjudicates too, not only a key. A carried window whose
    // session came back under a DIFFERENT key — a Restore All, an adoption, a
    // window the user rebuilt — is a superseded record of a shell that is on
    // screen right now, and appending it would write that session into the
    // manifest TWICE. The next launch then replays both windows and the second
    // ATTACH takes the shell off the first, which is how a window ends up
    // showing the shell another window is already running.
    var live_sessions: std.StringHashMapUnmanaged(void) = .empty;
    defer live_sessions.deinit(gpa);
    for (live) |win| try claimSessions(gpa, &live_sessions, win);

    var out: std.ArrayList(Window) = .empty;
    errdefer out.deinit(arena);
    try out.appendSlice(arena, live);

    // A malformed manifest could repeat a key; append each carried key once.
    var appended: std.StringHashMapUnmanaged(void) = .empty;
    defer appended.deinit(gpa);
    for (manifest) |win| {
        const key = windowKey(win);
        if (!carried.contains(key)) continue;
        // T1684: adjudicated by its sessions being live elsewhere. Dropped from
        // the carried set as well as from the output, exactly like a key that
        // came back — its future is the live capture's business now, and
        // leaving it in would re-append it on every sync forever.
        if (sessionsClaimed(&live_sessions, win)) {
            if (carried.fetchRemove(key)) |kv| gpa.free(kv.key);
            continue;
        }
        const gop = try appended.getOrPut(gpa, key);
        if (gop.found_existing) continue;
        try out.append(arena, win);
        // A carried window's OWN sessions are spoken for from here on, so two
        // carried entries naming one session cannot both ride along either.
        try claimSessions(gpa, &live_sessions, win);
    }
    return try out.toOwnedSlice(arena);
}

/// Whether ANY session `win` references is already spoken for by an accepted
/// window. One is enough — see `reconcile`'s second rule.
fn sessionsClaimed(claimed: *const std.StringHashMapUnmanaged(void), win: Window) bool {
    for (win.tabs) |tab| {
        for (tab.nodes) |node| {
            const leaf = node.leaf orelse continue;
            const sid = leaf.session_id orelse continue;
            if (sid.len == 0) continue;
            if (claimed.contains(sid)) return true;
        }
    }
    return false;
}

// =============================================================================
// Tests
// =============================================================================

const testing = std.testing;

test "serialize + parse round-trip preserves windows, tabs, tree, order" {
    const alloc = testing.allocator;

    // A two-tab window: tab 0 is a horizontal split of two leaves, tab 1 is a
    // single leaf. Plus a second single-pane window.
    const tab0_nodes = [_]Node{
        .{ .split = .{ .layout = "horizontal", .ratio = 0.5, .left = 1, .right = 2 } },
        .{ .leaf = .{ .session_id = "0123456789abcdef0123456789abcdef", .title = "left" } },
        .{ .leaf = .{ .session_id = "fedcba9876543210fedcba9876543210", .ipc_name = "logs" } },
    };
    const tab1_nodes = [_]Node{
        .{ .leaf = .{ .session_id = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" } },
    };
    const w0_tabs = [_]Tab{
        .{ .nodes = &tab0_nodes, .color = "blue", .hero_ratio = 0.3, .active = true },
        .{ .nodes = &tab1_nodes, .title = "pinned" },
    };
    const w1_nodes = [_]Node{
        .{ .leaf = .{ .session_id = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" } },
    };
    const w1_tabs = [_]Tab{.{ .nodes = &w1_nodes, .active = true }};
    const windows = [_]Window{
        .{
            .id = "win-0",
            .frame = .{ .x = 10, .y = 20, .w = 800, .h = 600 },
            .frame_dpi = 192,
            .maximized = false,
            .title_override = "My Window",
            .title_set_by_user = true,
            .ipc_name = "dev",
            .active_tab = 0,
            .tabs = &w0_tabs,
        },
        .{
            .id = "win-1",
            .frame = .{ .x = -5, .y = 0, .w = 1024, .h = 768 },
            .maximized = true,
            .active_tab = 0,
            .tabs = &w1_tabs,
        },
    };
    const file: File = .{ .windows = &windows };

    const body = try serialize(alloc, file);
    defer alloc.free(body);
    try testing.expect(std.mem.indexOf(u8, body, "\"version\":1") != null);
    // emit_null_optional_fields=false: absent optionals are dropped.
    try testing.expect(std.mem.indexOf(u8, body, "\"viewer_location\"") == null);

    var parsed = try parse(alloc, body);
    defer parsed.deinit();
    const v = parsed.value;
    try testing.expectEqual(@as(u32, 1), v.version);
    try testing.expectEqual(@as(usize, 2), v.windows.len);

    const w0 = v.windows[0];
    try testing.expectEqualStrings("win-0", w0.id);
    try testing.expect(w0.frame != null);
    try testing.expectEqual(@as(i32, 10), w0.frame.?.x);
    try testing.expectEqual(@as(i32, 600), w0.frame.?.h);
    // T1971: the scale the frame was measured at travels with it, and a
    // window captured without one stays absent rather than reading as 0.
    try testing.expectEqual(@as(?u32, 192), w0.frame_dpi);
    try testing.expectEqual(@as(?u32, null), v.windows[1].frame_dpi);
    // T2404: the user's pin keeps its owner; a window without one writes
    // nothing, so it reads back absent (a script's).
    try testing.expectEqual(@as(?bool, true), w0.title_set_by_user);
    try testing.expectEqual(@as(?bool, null), v.windows[1].title_set_by_user);
    try testing.expect(!w0.maximized);
    try testing.expectEqualStrings("My Window", w0.title_override.?);
    try testing.expectEqualStrings("dev", w0.ipc_name.?);
    try testing.expectEqual(@as(usize, 2), w0.tabs.len);

    const t0 = w0.tabs[0];
    try testing.expect(t0.active);
    try testing.expectEqualStrings("blue", t0.color.?);
    try testing.expectApproxEqAbs(@as(f32, 0.3), t0.hero_ratio.?, 0.001);
    try testing.expectEqual(@as(usize, 3), t0.nodes.len);
    // Root is the split.
    try testing.expect(!t0.nodes[0].isLeaf());
    const sp = t0.nodes[0].split.?;
    try testing.expectEqualStrings("horizontal", sp.layout);
    try testing.expectApproxEqAbs(@as(f32, 0.5), sp.ratio, 0.001);
    try testing.expectEqual(@as(u16, 1), sp.left);
    try testing.expectEqual(@as(u16, 2), sp.right);
    // Children are leaves with their session ids preserved in order.
    try testing.expect(t0.nodes[1].isLeaf());
    try testing.expectEqualStrings("0123456789abcdef0123456789abcdef", t0.nodes[1].leaf.?.session_id.?);
    try testing.expectEqualStrings("left", t0.nodes[1].leaf.?.title.?);
    try testing.expectEqualStrings("logs", t0.nodes[2].leaf.?.ipc_name.?);

    const t1 = w0.tabs[1];
    try testing.expect(!t1.active);
    try testing.expectEqualStrings("pinned", t1.title.?);
    try testing.expectEqual(@as(usize, 1), t1.nodes.len);
    try testing.expect(t1.nodes[0].isLeaf());

    const w1 = v.windows[1];
    try testing.expectEqualStrings("win-1", w1.id);
    try testing.expect(w1.maximized);
    try testing.expect(w1.title_override == null);
}

test "T109: screen snapshot + offset round-trip, and are absent when unset" {
    const alloc = testing.allocator;

    const nodes = [_]Node{
        .{ .leaf = .{
            .session_id = "0123456789abcdef0123456789abcdef",
            .screen_snapshot = "G1tIG1tKaGVsbG8=",
            .screen_snapshot_offset = 4_294_967_296, // > u32, so u64 is load-bearing
        } },
        .{ .leaf = .{ .session_id = "fedcba9876543210fedcba9876543210" } },
    };
    const tabs = [_]Tab{.{ .nodes = &nodes, .active = true }};
    const windows = [_]Window{.{ .id = "win-0", .tabs = &tabs }};

    const body = try serialize(alloc, .{ .windows = &windows });
    defer alloc.free(body);

    var parsed = try parse(alloc, body);
    defer parsed.deinit();
    const leaves = parsed.value.windows[0].tabs[0].nodes;
    try testing.expectEqualStrings("G1tIG1tKaGVsbG8=", leaves[0].leaf.?.screen_snapshot.?);
    try testing.expectEqual(@as(u64, 4_294_967_296), leaves[0].leaf.?.screen_snapshot_offset.?);
    // A leaf that recorded none stays null — that is the full-ring fallback.
    try testing.expect(leaves[1].leaf.?.screen_snapshot == null);
    try testing.expect(leaves[1].leaf.?.screen_snapshot_offset == null);
}

test "T109: a pre-snapshot manifest still loads, with null snapshot fields" {
    const alloc = testing.allocator;
    const body =
        \\{"version":1,"windows":[{"id":"win-0","active_tab":0,
        \\"tabs":[{"nodes":[{"leaf":{"session_id":"aaaa","pane_id":"p"}}],"active":true}]}]}
    ;
    var parsed = try parse(alloc, body);
    defer parsed.deinit();
    const leaf = parsed.value.windows[0].tabs[0].nodes[0].leaf.?;
    try testing.expectEqualStrings("aaaa", leaf.session_id.?);
    try testing.expect(leaf.screen_snapshot == null);
    try testing.expect(leaf.screen_snapshot_offset == null);
}

test "T4274: a banner shown under the pane header round-trips; absent reads hidden" {
    const alloc = testing.allocator;
    const nodes = [_]Node{
        .{ .leaf = .{ .session_id = "0123456789abcdef0123456789abcdef", .banner = "hi", .banner_shown = true } },
        .{ .leaf = .{ .session_id = "fedcba9876543210fedcba9876543210", .banner = "hi" } },
    };
    const tabs = [_]Tab{.{ .nodes = &nodes, .active = true }};
    const windows = [_]Window{.{ .id = "win-0", .tabs = &tabs }};
    const body = try serialize(alloc, .{ .windows = &windows });
    defer alloc.free(body);
    // Additive: written once, for the one leaf that is shown.
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, body, "\"banner_shown\""));
    var parsed = try parse(alloc, body);
    defer parsed.deinit();
    const leaves = parsed.value.windows[0].tabs[0].nodes;
    try testing.expectEqual(@as(?bool, true), leaves[0].leaf.?.banner_shown);
    try testing.expectEqual(@as(?bool, null), leaves[1].leaf.?.banner_shown);
}

test "T422: a pane's sticky banner round-trips, markdown source intact" {
    const alloc = testing.allocator;

    // The banner's raw markdown SOURCE, not its rendering — a restore re-runs
    // the same parser the user's `+set-banner` did, so the delimiters, the pipe
    // table and the escaped newlines all have to survive the JSON verbatim.
    const banner = "**T422** _in progress_\\n| job | state |\\n|---|---:|\\n| lint | `ok` |";
    const nodes = [_]Node{
        .{ .leaf = .{ .session_id = "0123456789abcdef0123456789abcdef", .banner = banner } },
        .{ .leaf = .{ .session_id = "fedcba9876543210fedcba9876543210" } },
    };
    const tabs = [_]Tab{.{ .nodes = &nodes, .active = true }};
    const windows = [_]Window{.{ .id = "win-0", .tabs = &tabs }};

    const body = try serialize(alloc, .{ .windows = &windows });
    defer alloc.free(body);

    var parsed = try parse(alloc, body);
    defer parsed.deinit();
    const leaves = parsed.value.windows[0].tabs[0].nodes;
    try testing.expectEqualStrings(banner, leaves[0].leaf.?.banner.?);
    // A pane with no banner records none, so restore leaves the slot free for
    // the session-interrupted notice rather than setting an empty banner.
    try testing.expect(leaves[1].leaf.?.banner == null);
}

test "T1832: a window's own gradient round-trips as its seed, past i64" {
    const alloc = testing.allocator;
    const nodes = [_]Node{.{ .leaf = .{ .session_id = "0123456789abcdef0123456789abcdef" } }};
    const tabs = [_]Tab{.{ .nodes = &nodes, .active = true }};
    // A seed above i64's range, as most of Mac's `1...UInt64.max` draws are.
    const windows = [_]Window{
        .{ .id = "win-0", .tabs = &tabs, .desk_variant = 0xF00D_CAFE_DEAD_BEEF },
        .{ .id = "win-1", .tabs = &tabs },
    };
    const body = try serialize(alloc, .{ .windows = &windows });
    defer alloc.free(body);
    // An ocean window writes nothing at all.
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, body, "desk_variant"));

    var parsed = try parse(alloc, body);
    defer parsed.deinit();
    try testing.expectEqual(@as(?u64, 0xF00D_CAFE_DEAD_BEEF), parsed.value.windows[0].desk_variant);
    try testing.expectEqual(@as(?u64, null), parsed.value.windows[1].desk_variant);
}

test "T1847: a window's pane sidebar pin and hidden flags round-trip" {
    const alloc = testing.allocator;
    const nodes = [_]Node{.{ .leaf = .{ .session_id = "0123456789abcdef0123456789abcdef" } }};
    const tabs = [_]Tab{.{ .nodes = &nodes, .active = true }};
    const windows = [_]Window{
        .{ .id = "win-0", .tabs = &tabs, .pane_sidebar_pinned = true, .pane_sidebar_hidden = false },
        .{ .id = "win-1", .tabs = &tabs, .pane_sidebar_pinned = false, .pane_sidebar_hidden = true },
        .{ .id = "win-2", .tabs = &tabs },
    };
    const body = try serialize(alloc, .{ .windows = &windows });
    defer alloc.free(body);
    // A window with no recorded flags writes none.
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, body, "pane_sidebar_pinned"));

    var parsed = try parse(alloc, body);
    defer parsed.deinit();
    const w = parsed.value.windows;
    try testing.expectEqual(@as(?bool, true), w[0].pane_sidebar_pinned);
    try testing.expectEqual(@as(?bool, false), w[0].pane_sidebar_hidden);
    try testing.expectEqual(@as(?bool, false), w[1].pane_sidebar_pinned);
    try testing.expectEqual(@as(?bool, true), w[1].pane_sidebar_hidden);
    try testing.expectEqual(@as(?bool, null), w[2].pane_sidebar_pinned);
    try testing.expectEqual(@as(?bool, null), w[2].pane_sidebar_hidden);
}

test "T2302: a window's pane sidebar order round-trips, and none is written until there is one" {
    const alloc = testing.allocator;
    const nodes = [_]Node{.{ .leaf = .{ .session_id = "0123456789abcdef0123456789abcdef" } }};
    const tabs = [_]Tab{.{ .nodes = &nodes, .active = true }};
    const order = [_][]const u8{
        "1D0A0B0C-0000-4000-8000-000000000002",
        "1D0A0B0C-0000-4000-8000-000000000001",
    };
    const windows = [_]Window{
        .{ .id = "win-0", .tabs = &tabs, .pane_sidebar_order = &order },
        .{ .id = "win-1", .tabs = &tabs },
    };
    const body = try serialize(alloc, .{ .windows = &windows });
    defer alloc.free(body);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, body, "pane_sidebar_order"));

    var parsed = try parse(alloc, body);
    defer parsed.deinit();
    const w = parsed.value.windows;
    try testing.expectEqual(@as(usize, 2), w[0].pane_sidebar_order.?.len);
    try testing.expectEqualStrings(order[0], w[0].pane_sidebar_order.?[0]);
    try testing.expectEqualStrings(order[1], w[0].pane_sidebar_order.?[1]);
    try testing.expect(w[1].pane_sidebar_order == null);
}

test "T3126: a tab's blades and focus history round-trip, and none is written until there is one" {
    const alloc = testing.allocator;
    const nodes = [_]Node{.{ .leaf = .{ .session_id = "0123456789abcdef0123456789abcdef" } }};
    const rows = [_]PaneStack.Collapse{.{ .leaves = &.{ 0, 1, 2 }, .start = 1, .count = 1, .shares = &.{1.0} }};
    const tabs = [_]Tab{
        .{ .nodes = &nodes, .active = true, .pane_stack = .{ .rows = &rows, .recency = &.{ 1, 0 } } },
        .{ .nodes = &nodes },
    };
    const windows = [_]Window{.{ .id = "win-0", .tabs = &tabs }};
    const body = try serialize(alloc, .{ .windows = &windows });
    defer alloc.free(body);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, body, "pane_stack"));

    var parsed = try parse(alloc, body);
    defer parsed.deinit();
    const t = parsed.value.windows[0].tabs;
    const ps = t[0].pane_stack.?;
    try testing.expectEqual(@as(usize, 1), ps.rows.len);
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2 }, ps.rows[0].leaves);
    try testing.expectEqual(@as(u32, 1), ps.rows[0].start);
    try testing.expectEqual(@as(u32, 1), ps.rows[0].count);
    try testing.expectEqualSlices(f64, &.{1.0}, ps.rows[0].shares.?);
    try testing.expectEqualSlices(u32, &.{ 1, 0 }, ps.recency);
    try testing.expect(t[1].pane_stack == null);
}

test "T3126: a manifest without blades still loads (Mac aManifestWithoutBladesStillLoads)" {
    const alloc = testing.allocator;
    const body =
        \\{"version":1,"windows":[{"id":"win-0","active_tab":0,
        \\"tabs":[{"nodes":[{"leaf":{"session_id":"aaaa"}}],"active":true,
        \\"pane_stack":{"rows":[{"leaves":[0,1],"start":0,"count":1,"future":7}],"recency":[0]}},
        \\{"nodes":[{"leaf":{"session_id":"bbbb"}}]}]}]}
    ;
    var parsed = try parse(alloc, body);
    defer parsed.deinit();
    // An unknown key inside the stack state is ignored like any other.
    try testing.expectEqual(@as(u32, 1), parsed.value.windows[0].tabs[0].pane_stack.?.rows[0].count);
    try testing.expect(parsed.value.windows[0].tabs[1].pane_stack == null);
}

test "T422: a pre-banner manifest still loads, with a null banner" {
    const alloc = testing.allocator;
    const body =
        \\{"version":1,"windows":[{"id":"win-0","active_tab":0,
        \\"tabs":[{"nodes":[{"leaf":{"session_id":"aaaa","title":"zsh"}}],"active":true}]}]}
    ;
    var parsed = try parse(alloc, body);
    defer parsed.deinit();
    const leaf = parsed.value.windows[0].tabs[0].nodes[0].leaf.?;
    try testing.expectEqualStrings("zsh", leaf.title.?);
    try testing.expect(leaf.banner == null);
}

test "T752: a pane's working directory round-trips, remote-native path intact" {
    const alloc = testing.allocator;

    // Two leaves on purpose: a windows-native path with backslashes (which the
    // JSON has to escape and give back byte for byte) and a POSIX one, because
    // a cross-machine leaf records the path as the machine that RUNS it spells
    // it — that is the value the agent OPEN wants.
    const nodes = [_]Node{
        .{ .leaf = .{
            .session_id = "0123456789abcdef0123456789abcdef",
            .working_directory = "D:\\git\\ghoztty",
        } },
        .{ .leaf = .{
            .session_id = "fedcba9876543210fedcba9876543210",
            .working_directory = "/home/dave/src/ghoztty",
        } },
        .{ .leaf = .{ .session_id = "11111111111111111111111111111111" } },
    };
    const tabs = [_]Tab{.{ .nodes = &nodes, .active = true }};
    const windows = [_]Window{.{ .id = "win-0", .tabs = &tabs }};

    const body = try serialize(alloc, .{ .windows = &windows });
    defer alloc.free(body);

    var parsed = try parse(alloc, body);
    defer parsed.deinit();
    const leaves = parsed.value.windows[0].tabs[0].nodes;
    try testing.expectEqualStrings("D:\\git\\ghoztty", leaves[0].leaf.?.working_directory.?);
    try testing.expectEqualStrings("/home/dave/src/ghoztty", leaves[1].leaf.?.working_directory.?);
    // A pane with no directory to record writes none rather than an empty
    // string, so a restore asks for the agent's default the way it always did.
    try testing.expect(leaves[2].leaf.?.working_directory == null);
}

test "T752: a pre-working-directory manifest still loads, with a null directory" {
    const alloc = testing.allocator;
    const body =
        \\{"version":1,"windows":[{"id":"win-0","active_tab":0,
        \\"tabs":[{"nodes":[{"leaf":{"session_id":"aaaa","title":"pwsh"}}],"active":true}]}]}
    ;
    var parsed = try parse(alloc, body);
    defer parsed.deinit();
    const leaf = parsed.value.windows[0].tabs[0].nodes[0].leaf.?;
    try testing.expectEqualStrings("pwsh", leaf.title.?);
    try testing.expect(leaf.working_directory == null);
}

test "T109: snapshot budget rejects an oversized pane and stops at the file ceiling" {
    var budget: SnapshotBudget = .{};

    // Nothing to record is not a claim.
    try testing.expect(!budget.take(0));
    try testing.expectEqual(@as(usize, 0), budget.used);

    // Over the per-pane ceiling ⇒ refused, and it spends nothing, so the panes
    // behind it are unaffected.
    try testing.expect(!budget.take(screen_snapshot_max_pane_bytes + 1));
    try testing.expectEqual(@as(usize, 0), budget.used);
    try testing.expect(budget.take(screen_snapshot_max_pane_bytes));
    try testing.expectEqual(screen_snapshot_max_pane_bytes, budget.used);

    // Fill the file budget exactly, then refuse the next byte.
    var full: SnapshotBudget = .{};
    var taken: usize = 0;
    while (taken + screen_snapshot_max_pane_bytes <= screen_snapshot_total_bytes) : (taken += screen_snapshot_max_pane_bytes) {
        try testing.expect(full.take(screen_snapshot_max_pane_bytes));
    }
    try testing.expectEqual(screen_snapshot_total_bytes, full.used);
    try testing.expect(!full.take(1));

    // The ceiling leaves room for the topology itself.
    try testing.expect(screen_snapshot_total_bytes < max_file_bytes);
}

test "T412: paneCount counts every leaf and no split, across tabs and windows" {
    const leaf: Node = .{ .leaf = .{ .pane_id = "p" } };
    const split: Node = .{ .split = .{ .layout = "horizontal", .ratio = 0.5, .left = 1, .right = 2 } };

    // An empty file, and a file whose windows have no tabs, both cost nothing —
    // the number has to be honest at zero or it cannot be read as a rate.
    try testing.expectEqual(@as(usize, 0), (File{}).paneCount());
    try testing.expectEqual(@as(usize, 0), (File{ .windows = &.{.{ .id = "w" }} }).paneCount());

    // One window, two tabs: a 3-pane tab (root split + two leaves is 3 nodes,
    // 2 of them leaves) and a single-pane tab.
    const one: File = .{ .windows = &.{.{ .id = "w0", .tabs = &.{
        .{ .nodes = &.{ split, leaf, leaf } },
        .{ .nodes = &.{leaf} },
    } }} };
    try testing.expectEqual(@as(usize, 3), one.paneCount());

    // A second window adds its own leaves rather than replacing the count.
    const two: File = .{ .windows = &.{
        .{ .id = "w0", .tabs = &.{.{ .nodes = &.{ split, leaf, leaf } }} },
        .{ .id = "w1", .tabs = &.{.{ .nodes = &.{leaf} }} },
    } };
    try testing.expectEqual(@as(usize, 3), two.paneCount());
}

test "serialize an empty window set is a present empty array" {
    const alloc = testing.allocator;
    const body = try serialize(alloc, .{});
    defer alloc.free(body);
    try testing.expect(std.mem.indexOf(u8, body, "\"windows\":[]") != null);

    var parsed = try parse(alloc, body);
    defer parsed.deinit();
    try testing.expectEqual(@as(usize, 0), parsed.value.windows.len);
}

test "writeAtomic + load round-trip; no .tmp leftover; missing file loads null" {
    const alloc = testing.allocator;

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    const path = try std.fs.path.join(alloc, &.{ dir_path, "state", "session-layout.json" });
    defer alloc.free(path);

    try testing.expect((try load(alloc, path)) == null);

    const nodes = [_]Node{.{ .leaf = .{ .session_id = "abcabcabcabcabcabcabcabcabcabcab" } }};
    const tabs = [_]Tab{.{ .nodes = &nodes, .active = true }};
    const windows = [_]Window{.{ .id = "w1", .tabs = &tabs, .frame = .{ .x = 1, .y = 2, .w = 3, .h = 4 } }};
    const body = try serialize(alloc, .{ .windows = &windows });
    defer alloc.free(body);
    try writeAtomic(alloc, path, body);

    // No staging leftover of any name — the parent holds exactly the file.
    {
        var dir = try std.fs.cwd().openDir(std.fs.path.dirname(path).?, .{ .iterate = true });
        defer dir.close();
        var it = dir.iterate();
        var count: usize = 0;
        while (try it.next()) |entry| {
            count += 1;
            try testing.expectEqualStrings("session-layout.json", entry.name);
        }
        try testing.expectEqual(@as(usize, 1), count);
    }

    var loaded = (try load(alloc, path)).?;
    defer loaded.deinit();
    try testing.expectEqual(@as(usize, 1), loaded.value.windows.len);
    try testing.expectEqualStrings("w1", loaded.value.windows[0].id);
    try testing.expectEqualStrings(
        "abcabcabcabcabcabcabcabcabcabcab",
        loaded.value.windows[0].tabs[0].nodes[0].leaf.?.session_id.?,
    );
}

test "T922: the write-skip rule sees a changed pane SCREEN, not just topology" {
    const alloc = testing.allocator;

    const tabs = [_]Tab{.{ .nodes = &[_]Node{.{ .leaf = .{
        .session_id = "abcabcabcabcabcabcabcabcabcabcab",
        .screen_snapshot = "b2xkIHNjcmVlbg==",
        .screen_snapshot_offset = 4096,
    } }}, .active = true }};
    const windows = [_]Window{.{ .id = "w1", .tabs = &tabs }};

    // The same topology captured twice is the same body: an idle terminal must
    // not cost a manifest rewrite on every refresh tick.
    const first = bodyId(alloc, .{ .windows = &windows }).?;
    try testing.expect(first.eql(bodyId(alloc, .{ .windows = &windows }).?));

    // A pane that painted something new IS a change, even though no window,
    // tab or split moved — the whole reason the refresh exists.
    const moved_tabs = [_]Tab{.{ .nodes = &[_]Node{.{ .leaf = .{
        .session_id = "abcabcabcabcabcabcabcabcabcabcab",
        .screen_snapshot = "bmV3IHNjcmVlbg==",
        .screen_snapshot_offset = 8192,
    } }}, .active = true }};
    const moved = [_]Window{.{ .id = "w1", .tabs = &moved_tabs }};
    try testing.expect(!first.eql(bodyId(alloc, .{ .windows = &moved }).?));
}

test "T922: an empty window set is its own identity, never a body hash" {
    const alloc = testing.allocator;

    const empty = bodyId(alloc, .{}).?;
    try testing.expect(empty.eql(.deleted));
    try testing.expect(empty.eql(bodyId(alloc, .{ .windows = &.{} }).?));

    const tabs = [_]Tab{.{ .nodes = &[_]Node{.{ .leaf = .{ .session_id = "a" } }}, .active = true }};
    const windows = [_]Window{.{ .id = "w1", .tabs = &tabs }};
    try testing.expect(!empty.eql(bodyId(alloc, .{ .windows = &windows }).?));
}

test "viewer leaf round-trips all four fields; a terminal leaf emits none of them" {
    const alloc = testing.allocator;

    // A mixed tab: a terminal leaf beside a viewer leaf that has navigated away
    // from where it was opened (location != home) and carries an origin
    // directory its location could never be re-derived from.
    const nodes = [_]Node{
        .{ .split = .{ .layout = "vertical", .ratio = 0.6, .left = 1, .right = 2 } },
        .{ .leaf = .{ .session_id = "abcabcabcabcabcabcabcabcabcabcab", .pane_id = "t-1" } },
        .{ .leaf = .{
            .pane_id = "v-1",
            .ipc_name = "doc",
            .kind = kind_viewer,
            .viewer_location = "https://example.com/",
            .viewer_home_location = "D:\\git\\ghoztty\\README.md",
            .viewer_origin_directory = "D:\\git\\ghoztty",
        } },
    };
    const tabs = [_]Tab{.{ .nodes = &nodes, .active = true }};
    const windows = [_]Window{.{ .id = "w1", .tabs = &tabs }};

    const body = try serialize(alloc, .{ .windows = &windows });
    defer alloc.free(body);

    var parsed = try parse(alloc, body);
    defer parsed.deinit();
    const out = parsed.value.windows[0].tabs[0].nodes;

    // The terminal leaf keeps its session and stays kind-less — that ABSENCE is
    // the compatibility rule (absent kind ⇒ terminal), so it is asserted on the
    // bytes and not just on the parsed value.
    const term = out[1].leaf.?;
    try testing.expect(!term.isViewer());
    try testing.expect(term.kind == null);
    try testing.expect(term.viewer_home_location == null);
    try testing.expect(term.viewer_origin_directory == null);
    try testing.expect(std.mem.indexOf(u8, body, "\"pane_id\":\"t-1\",\"kind\"") == null);

    const view = out[2].leaf.?;
    try testing.expect(view.isViewer());
    try testing.expect(view.session_id == null);
    try testing.expectEqualStrings("doc", view.ipc_name.?);
    try testing.expectEqualStrings("v-1", view.pane_id.?);
    try testing.expectEqualStrings("https://example.com/", view.viewer_location.?);
    try testing.expectEqualStrings("D:\\git\\ghoztty\\README.md", view.viewer_home_location.?);
    try testing.expectEqualStrings("D:\\git\\ghoztty", view.viewer_origin_directory.?);
}

test "a pre-viewer manifest still loads: absent kind reads as a terminal leaf" {
    const alloc = testing.allocator;

    // Bytes as a build that predates viewer panes wrote them — no `kind`, and
    // an unknown future field beside it to prove `ignore_unknown_fields` still
    // covers the other direction of the same contract.
    const body =
        \\{"version":1,"windows":[{"id":"w1","tabs":[{"nodes":[
        \\{"leaf":{"session_id":"abcabcabcabcabcabcabcabcabcabcab","future_field":7}}
        \\],"active":true}]}]}
    ;
    var parsed = try parse(alloc, body);
    defer parsed.deinit();
    const leaf = parsed.value.windows[0].tabs[0].nodes[0].leaf.?;
    try testing.expect(!leaf.isViewer());
    try testing.expectEqualStrings("abcabcabcabcabcabcabcabcabcabcab", leaf.session_id.?);
}

test "an unrecognized kind is not a viewer, so a newer kind degrades to terminal" {
    // The additive-evolution rule applied to `kind` itself: a manifest from a
    // build that grows a third leaf kind must not have its leaves silently
    // treated as viewers here (which would try to navigate a null location).
    const leaf: Leaf = .{ .kind = "hologram", .session_id = null };
    try testing.expect(!leaf.isViewer());
}

test "window uuid round-trips, is dropped when absent, and falls back to id" {
    const alloc = testing.allocator;

    const nodes = [_]Node{.{ .leaf = .{ .session_id = "abcabcabcabcabcabcabcabcabcabcab" } }};
    const tabs = [_]Tab{.{ .nodes = &nodes, .active = true }};
    const windows = [_]Window{
        .{ .id = "window-1", .uuid = "1AC1F1F0-0000-4000-8000-000000000001", .tabs = &tabs },
        .{ .id = "win-1", .tabs = &tabs },
    };
    const body = try serialize(alloc, .{ .windows = &windows });
    defer alloc.free(body);
    // Present on the window that has one; dropped entirely on the one that
    // doesn't (emit_null_optional_fields=false), so a pre-T338 reader sees the
    // same bytes it always did.
    try testing.expect(std.mem.indexOf(u8, body, "\"uuid\":\"1AC1F1F0") != null);
    try testing.expectEqual(
        @as(?usize, null),
        std.mem.indexOf(u8, body, "\"id\":\"win-1\",\"uuid\""),
    );

    var parsed = try parse(alloc, body);
    defer parsed.deinit();
    try testing.expectEqualStrings(
        "1AC1F1F0-0000-4000-8000-000000000001",
        parsed.value.windows[0].uuid.?,
    );
    try testing.expect(parsed.value.windows[1].uuid == null);

    // A manifest from a pre-T338 build parses with a null uuid, which is what
    // makes `uuid orelse id` the correct key derivation for both.
    const legacy =
        \\{"version":1,"windows":[{"id":"win-0","tabs":[{"nodes":[{"leaf":{}}]}]}]}
    ;
    var old = try parse(alloc, legacy);
    defer old.deinit();
    try testing.expect(old.value.windows[0].uuid == null);
    try testing.expectEqualStrings("win-0", old.value.windows[0].uuid orelse old.value.windows[0].id);
}

test "parse tolerates unknown fields and missing optionals (additive interop)" {
    const alloc = testing.allocator;
    // A future build added a per-window field and a per-leaf field we don't
    // know; a leaf omits every optional. Both must parse cleanly.
    const body =
        \\{"version":1,"future_top":true,"windows":[
        \\  {"id":"w","futureWin":42,"tabs":[
        \\    {"nodes":[{"leaf":{"futureLeaf":"x"}}]}
        \\  ]}
        \\]}
    ;
    var parsed = try parse(alloc, body);
    defer parsed.deinit();
    try testing.expectEqual(@as(usize, 1), parsed.value.windows.len);
    const w = parsed.value.windows[0];
    try testing.expectEqualStrings("w", w.id);
    try testing.expect(w.frame == null);
    try testing.expectEqual(@as(usize, 1), w.tabs.len);
    const leaf = w.tabs[0].nodes[0].leaf.?;
    try testing.expect(leaf.session_id == null);
    try testing.expect(leaf.title == null);
}

test "T1838: stash_index round-trips, and an on-screen leaf writes none" {
    const alloc = testing.allocator;
    var nodes = [_]Node{
        .{ .split = .{ .layout = "horizontal", .ratio = 0.5, .left = 1, .right = 2 } },
        .{ .leaf = .{ .session_id = "a" } },
        .{ .leaf = .{ .session_id = "b", .stash_index = 0 } },
    };
    var tabs = [_]Tab{.{ .nodes = &nodes, .active = true }};
    var wins = [_]Window{.{ .id = "w", .tabs = &tabs }};
    const bytes = try serialize(alloc, .{ .windows = &wins });
    defer alloc.free(bytes);
    // Written only where there is a stash: an older reader sees nothing new
    // on an ordinary leaf, and ignores it on a stashed one.
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, bytes, "\"stash_index\""));

    var parsed = try parse(alloc, bytes);
    defer parsed.deinit();
    const back = parsed.value.windows[0].tabs[0].nodes;
    try testing.expect(back[1].leaf.?.stash_index == null);
    try testing.expectEqual(@as(?u32, 0), back[2].leaf.?.stash_index);
}

test "T4306: pane_tab round-trips, a plain leaf writes none, and an old manifest loads" {
    const alloc = testing.allocator;
    var nodes = [_]Node{
        .{ .split = .{ .layout = "horizontal", .ratio = 0.5, .left = 1, .right = 2 } },
        .{ .leaf = .{ .session_id = "a", .pane_tab = .{ .group = 0, .index = 0, .active = true } } },
        .{ .leaf = .{ .session_id = "b", .pane_tab = .{ .group = 0, .index = 1 } } },
    };
    var tabs = [_]Tab{.{ .nodes = &nodes, .active = true }};
    var wins = [_]Window{.{ .id = "w", .tabs = &tabs }};
    const bytes = try serialize(alloc, .{ .windows = &wins });
    defer alloc.free(bytes);
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, bytes, "\"pane_tab\""));
    // `active` is written only for the tab on show, like Mac's: once for the
    // window tab's own `active` and once for leaf a, never for leaf b.
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, bytes, "\"active\""));

    var parsed = try parse(alloc, bytes);
    defer parsed.deinit();
    const back = parsed.value.windows[0].tabs[0].nodes;
    try testing.expectEqual(PaneTab{ .group = 0, .index = 0, .active = true }, back[1].leaf.?.pane_tab.?);
    try testing.expectEqual(PaneTab{ .group = 0, .index = 1, .active = null }, back[2].leaf.?.pane_tab.?);

    // A manifest from before the field: every leaf decodes with none.
    const old =
        \\{"version":1,"windows":[{"id":"w","tabs":[{"nodes":[{"leaf":{"session_id":"a"}}],"active":true}]}]}
    ;
    var p_old = try parse(alloc, old);
    defer p_old.deinit();
    try testing.expect(p_old.value.windows[0].tabs[0].nodes[0].leaf.?.pane_tab == null);
}

test "T3176: a pane's tint and user-set title round-trip, and a plain pane writes neither" {
    const alloc = testing.allocator;
    var nodes = [_]Node{
        .{ .split = .{ .layout = "horizontal", .ratio = 0.5, .left = 1, .right = 2 } },
        .{ .leaf = .{ .session_id = "a", .title = "zsh" } },
        .{ .leaf = .{ .session_id = "b", .title = "build", .title_set_by_user = true, .tint = "#1a2b3c" } },
    };
    var tabs = [_]Tab{.{ .nodes = &nodes, .active = true }};
    var wins = [_]Window{.{ .id = "w", .tabs = &tabs }};
    const bytes = try serialize(alloc, .{ .windows = &wins });
    defer alloc.free(bytes);
    // Additive: only the pane that has them writes them, so an older reader
    // sees nothing new on an ordinary leaf.
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, bytes, "\"tint\""));
    // Window.title_set_by_user shares the key; this file has one leaf's worth.
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, bytes, "\"title_set_by_user\""));

    var parsed = try parse(alloc, bytes);
    defer parsed.deinit();
    const back = parsed.value.windows[0].tabs[0].nodes;
    try testing.expect(back[1].leaf.?.title_set_by_user == null);
    try testing.expect(back[1].leaf.?.tint == null);
    try testing.expectEqual(@as(?bool, true), back[2].leaf.?.title_set_by_user);
    try testing.expectEqualStrings("#1a2b3c", back[2].leaf.?.tint.?);
}

// -- reconcile (T194) ---------------------------------------------------------

/// One single-pane window keyed by `uuid`, holding session `sid`.
fn reconcileWindow(
    id: []const u8,
    uuid: ?[]const u8,
    sid: ?[]const u8,
    nodes: *[1]Node,
    tabs: *[1]Tab,
) Window {
    nodes[0] = .{ .leaf = .{ .session_id = sid } };
    tabs[0] = .{ .nodes = nodes, .active = true };
    return .{ .id = id, .uuid = uuid, .tabs = tabs };
}

test "reconcile: agent-only windows are ADDED after the local ones" {
    const alloc = testing.allocator;
    var ln: [1]Node = undefined;
    var lt: [1]Tab = undefined;
    var an: [1]Node = undefined;
    var at: [1]Tab = undefined;
    const local = [_]Window{reconcileWindow("window-1", "uuid-local", "sess-a", &ln, &lt)};
    const agent = [_]Window{reconcileWindow("window-9", "uuid-agent", "sess-b", &an, &at)};

    const r = try reconcile(alloc, &local, &agent);
    defer alloc.free(r.windows);
    try testing.expectEqual(@as(usize, 2), r.windows.len);
    try testing.expectEqual(@as(usize, 1), r.adopted);
    // Local first, in file order; the recovered window trails it.
    try testing.expectEqualStrings("uuid-local", r.windows[0].uuid.?);
    try testing.expectEqualStrings("uuid-agent", r.windows[1].uuid.?);
}

test "reconcile: an empty local manifest recovers the agent's whole set" {
    const alloc = testing.allocator;
    var n0: [1]Node = undefined;
    var t0: [1]Tab = undefined;
    var n1: [1]Node = undefined;
    var t1: [1]Tab = undefined;
    const agent = [_]Window{
        reconcileWindow("win-0", "uuid-0", "sess-0", &n0, &t0),
        reconcileWindow("win-1", "uuid-1", "sess-1", &n1, &t1),
    };

    // This is the crash case the row exists for: the manifest regressed to
    // nothing while every PTY is still alive in the agent.
    const r = try reconcile(alloc, &.{}, &agent);
    defer alloc.free(r.windows);
    try testing.expectEqual(@as(usize, 2), r.windows.len);
    try testing.expectEqual(@as(usize, 2), r.adopted);
}

test "reconcile: adoptedWindows is exactly the agent-only tail" {
    const alloc = testing.allocator;
    var ln: [1]Node = undefined;
    var lt: [1]Tab = undefined;
    var an: [1]Node = undefined;
    var at: [1]Tab = undefined;
    var bn: [1]Node = undefined;
    var bt: [1]Tab = undefined;
    const local = [_]Window{reconcileWindow("window-1", "uuid-local", "sess-a", &ln, &lt)};
    const agent = [_]Window{
        // Same key as the local one: a mirror, not an adoption.
        reconcileWindow("window-1", "uuid-local", "sess-a", &an, &at),
        reconcileWindow("window-9", "uuid-orphan", "sess-b", &bn, &bt),
    };

    const r = try reconcile(alloc, &local, &agent);
    defer alloc.free(r.windows);
    const adopted = r.adoptedWindows();
    try testing.expectEqual(@as(usize, 1), adopted.len);
    try testing.expectEqualStrings("uuid-orphan", adopted[0].uuid.?);

    // Nothing adopted ⇒ an empty tail, never an out-of-range slice.
    const r2 = try reconcile(alloc, &local, &.{});
    defer alloc.free(r2.windows);
    try testing.expectEqual(@as(usize, 0), r2.adoptedWindows().len);
}

test "shownHere: a live key or a live session makes an agent window ours already" {
    const alloc = testing.allocator;
    var n0: [1]Node = undefined;
    var t0: [1]Tab = undefined;
    var n1: [1]Node = undefined;
    var t1: [1]Tab = undefined;
    var n2: [1]Node = undefined;
    var t2: [1]Tab = undefined;
    const mirror = reconcileWindow("window-1", "uuid-live", "sess-x", &n0, &t0);
    const same_shell = reconcileWindow("window-7", "uuid-other", "sess-live", &n1, &t1);
    const orphan = reconcileWindow("window-9", "uuid-orphan", "sess-orphan", &n2, &t2);

    var keys: std.StringHashMapUnmanaged(void) = .empty;
    defer keys.deinit(alloc);
    var sessions: std.StringHashMapUnmanaged(void) = .empty;
    defer sessions.deinit(alloc);

    // Nothing on screen: nothing is ours, including the would-be duplicates.
    try testing.expect(!shownHere(mirror, &keys, &sessions));
    try testing.expect(!shownHere(same_shell, &keys, &sessions));

    try keys.put(alloc, "uuid-live", {});
    try sessions.put(alloc, "sess-live", {});

    // Our own mirror read back, by key.
    try testing.expect(shownHere(mirror, &keys, &sessions));
    // A different key naming a shell a live pane is showing.
    try testing.expect(shownHere(same_shell, &keys, &sessions));
    // The crash orphan the deferred pass exists to bring back.
    try testing.expect(!shownHere(orphan, &keys, &sessions));
}

test "T2842: the launch pass drops the launch command's own window and keeps the orphans" {
    const alloc = testing.allocator;
    var n0: [1]Node = undefined;
    var t0: [1]Tab = undefined;
    var n1: [1]Node = undefined;
    var t1: [1]Tab = undefined;
    var n2: [1]Node = undefined;
    var t2: [1]Tab = undefined;
    // 2026-11-08's shape: the union holds two genuine crash orphans and the
    // launch command's window, read back from the agent's store by its session
    // (its blob landed under a key the pull had never seen).
    const orphan_a = reconcileWindow("window-1", "uuid-a", "sess-a", &n0, &t0);
    const ours = reconcileWindow("window-1", "uuid-launch", "sess-launch", &n1, &t1);
    const orphan_b = reconcileWindow("window-3", "uuid-b", "sess-b", &n2, &t2);
    const offered = [_]Window{ orphan_a, ours, orphan_b };

    var keys: std.StringHashMapUnmanaged(void) = .empty;
    defer keys.deinit(alloc);
    var sessions: std.StringHashMapUnmanaged(void) = .empty;
    defer sessions.deinit(alloc);
    var out: std.ArrayList(Window) = .empty;
    defer out.deinit(alloc);

    // Nothing on screen (an ordinary launch): the whole set, in order.
    try testing.expectEqual(@as(usize, 3), try appendNotShownHere(alloc, &offered, &keys, &sessions, &out));
    try testing.expectEqualStrings("uuid-b", out.items[2].uuid.?);
    out.clearRetainingCapacity();

    // The launch command's pane holds sess-launch: its window is not rebuilt,
    // and both orphans still are.
    try sessions.put(alloc, "sess-launch", {});
    try testing.expectEqual(@as(usize, 2), try appendNotShownHere(alloc, &offered, &keys, &sessions, &out));
    try testing.expectEqualStrings("uuid-a", out.items[0].uuid.?);
    try testing.expectEqualStrings("uuid-b", out.items[1].uuid.?);
    out.clearRetainingCapacity();

    // Same answer by key alone (the mirror read back before its session id
    // was published).
    sessions.clearRetainingCapacity();
    try keys.put(alloc, "uuid-launch", {});
    try testing.expectEqual(@as(usize, 2), try appendNotShownHere(alloc, &offered, &keys, &sessions, &out));
}

test "reconcile: LOCAL wins on a key collision" {
    const alloc = testing.allocator;
    var ln: [1]Node = undefined;
    var lt: [1]Tab = undefined;
    var an: [1]Node = undefined;
    var at: [1]Tab = undefined;
    // Same uuid, different `id` and title-bearing content: the agent copy is a
    // mirror of an older write of the same window.
    const local = [_]Window{reconcileWindow("fresh", "uuid-same", "sess-a", &ln, &lt)};
    const agent = [_]Window{reconcileWindow("stale", "uuid-same", "sess-a", &an, &at)};

    const r = try reconcile(alloc, &local, &agent);
    defer alloc.free(r.windows);
    try testing.expectEqual(@as(usize, 1), r.windows.len);
    try testing.expectEqual(@as(usize, 0), r.adopted);
    try testing.expectEqualStrings("fresh", r.windows[0].id);
}

test "reconcile: a pre-T338 entry keys on its id, so it still collides" {
    const alloc = testing.allocator;
    var ln: [1]Node = undefined;
    var lt: [1]Tab = undefined;
    var an: [1]Node = undefined;
    var at: [1]Tab = undefined;
    const local = [_]Window{reconcileWindow("win-0", null, "sess-a", &ln, &lt)};
    const agent = [_]Window{reconcileWindow("win-0", null, "sess-a", &an, &at)};

    const r = try reconcile(alloc, &local, &agent);
    defer alloc.free(r.windows);
    try testing.expectEqual(@as(usize, 1), r.windows.len);
    try testing.expectEqual(@as(usize, 0), r.adopted);
}

test "reconcile: an agent window whose session is already claimed is dropped" {
    const alloc = testing.allocator;
    var ln: [1]Node = undefined;
    var lt: [1]Tab = undefined;
    var an: [1]Node = undefined;
    var at: [1]Tab = undefined;
    // A NEW key but the SAME session: restoring both would hand the agent two
    // attaches for one PTY and blank the first window to make a copy of it.
    const local = [_]Window{reconcileWindow("window-1", "uuid-local", "sess-a", &ln, &lt)};
    const agent = [_]Window{reconcileWindow("window-1", "uuid-other", "sess-a", &an, &at)};

    const r = try reconcile(alloc, &local, &agent);
    defer alloc.free(r.windows);
    try testing.expectEqual(@as(usize, 1), r.windows.len);
    try testing.expectEqual(@as(usize, 0), r.adopted);
    try testing.expectEqualStrings("uuid-local", r.windows[0].uuid.?);
}

test "reconcile: session-less windows never collide with each other" {
    const alloc = testing.allocator;
    var ln: [1]Node = undefined;
    var lt: [1]Tab = undefined;
    var an: [1]Node = undefined;
    var at: [1]Tab = undefined;
    // A viewer-only / never-agent-backed window claims no session, so the
    // "already claimed" rule must not fold two of them into one.
    const local = [_]Window{reconcileWindow("window-1", "uuid-local", null, &ln, &lt)};
    const agent = [_]Window{reconcileWindow("window-2", "uuid-agent", null, &an, &at)};

    const r = try reconcile(alloc, &local, &agent);
    defer alloc.free(r.windows);
    try testing.expectEqual(@as(usize, 2), r.windows.len);
    try testing.expectEqual(@as(usize, 1), r.adopted);
}

test "reconcile: both sides empty is an empty answer, not an error" {
    const alloc = testing.allocator;
    const r = try reconcile(alloc, &.{}, &.{});
    defer alloc.free(r.windows);
    try testing.expectEqual(@as(usize, 0), r.windows.len);
    try testing.expectEqual(@as(usize, 0), r.adopted);
}

/// A carried-key set holding gpa-duped copies of `keys`, for the T590 tests.
fn carriedSet(
    alloc: Allocator,
    keys: []const []const u8,
) !std.StringHashMapUnmanaged(void) {
    var set: std.StringHashMapUnmanaged(void) = .empty;
    errdefer set.deinit(alloc);
    for (keys) |k| try set.put(alloc, try alloc.dupe(u8, k), {});
    return set;
}

fn freeCarriedSet(alloc: Allocator, set: *std.StringHashMapUnmanaged(void)) void {
    var it = set.iterator();
    while (it.next()) |e| alloc.free(e.key_ptr.*);
    set.deinit(alloc);
}

test "T590: a carried manifest window rides along after the live capture" {
    const alloc = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var ln: [1]Node = undefined;
    var lt: [1]Tab = undefined;
    var mn: [1]Node = undefined;
    var mt: [1]Tab = undefined;
    var on: [1]Node = undefined;
    var ot: [1]Tab = undefined;
    // The blank startup window is live; the manifest still holds the window the
    // agentless launch could not restore, plus one that was POSITIVELY dropped
    // (its key is not carried) and must stay dropped.
    const live = [_]Window{reconcileWindow("blank", "uuid-live", null, &ln, &lt)};
    const manifest = [_]Window{
        reconcileWindow("old", "uuid-old", "sess-a", &mn, &mt),
        reconcileWindow("dead", "uuid-dead", "sess-b", &on, &ot),
    };
    var carried = try carriedSet(alloc, &.{"uuid-old"});
    defer freeCarriedSet(alloc, &carried);

    const out = try mergeCarried(arena, alloc, &live, &manifest, &carried);
    try testing.expectEqual(@as(usize, 2), out.len);
    try testing.expectEqualStrings("uuid-live", out[0].uuid.?);
    try testing.expectEqualStrings("uuid-old", out[1].uuid.?);
    // The carry persists for the NEXT sync too — nothing adjudicated it.
    try testing.expectEqual(@as(usize, 1), carried.count());
}

test "T590: a carried key that is live again is adjudicated, not duplicated" {
    const alloc = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var ln: [1]Node = undefined;
    var lt: [1]Tab = undefined;
    var mn: [1]Node = undefined;
    var mt: [1]Tab = undefined;
    // The carried window came back (a later Restore All): the live capture and
    // the on-disk manifest both hold its key.
    const live = [_]Window{reconcileWindow("back", "uuid-back", "sess-a", &ln, &lt)};
    const manifest = [_]Window{reconcileWindow("back", "uuid-back", "sess-a", &mn, &mt)};
    var carried = try carriedSet(alloc, &.{"uuid-back"});
    defer freeCarriedSet(alloc, &carried);

    const out = try mergeCarried(arena, alloc, &live, &manifest, &carried);
    try testing.expectEqual(@as(usize, 1), out.len);
    try testing.expectEqualStrings("back", out[0].id);
    // Adjudicated: the key left the carry set (and was freed), so a later
    // CLOSE of the window shrinks the manifest — it cannot resurrect.
    try testing.expectEqual(@as(usize, 0), carried.count());
}

test "T590: nothing carried returns the live capture untouched" {
    const alloc = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var ln: [1]Node = undefined;
    var lt: [1]Tab = undefined;
    var mn: [1]Node = undefined;
    var mt: [1]Tab = undefined;
    const live = [_]Window{reconcileWindow("w", "uuid-w", null, &ln, &lt)};
    const manifest = [_]Window{reconcileWindow("old", "uuid-old", "sess-a", &mn, &mt)};
    var carried: std.StringHashMapUnmanaged(void) = .empty;
    defer carried.deinit(alloc);

    const out = try mergeCarried(arena, alloc, &live, &manifest, &carried);
    // Identity, not a copy: the healthy-agent sync path stays allocation-free.
    try testing.expectEqual(live[0..].ptr, out.ptr);
    try testing.expectEqual(@as(usize, 1), out.len);
}

test "T590: a duplicated manifest key is appended once" {
    const alloc = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var an: [1]Node = undefined;
    var at: [1]Tab = undefined;
    var bn: [1]Node = undefined;
    var bt: [1]Tab = undefined;
    const manifest = [_]Window{
        reconcileWindow("old", "uuid-old", "sess-a", &an, &at),
        reconcileWindow("old2", "uuid-old", "sess-a", &bn, &bt),
    };
    var carried = try carriedSet(alloc, &.{"uuid-old"});
    defer freeCarriedSet(alloc, &carried);

    const out = try mergeCarried(arena, alloc, &.{}, &manifest, &carried);
    try testing.expectEqual(@as(usize, 1), out.len);
    try testing.expectEqualStrings("old", out[0].id);
}

test "T1684: a carried window whose session is live under another key is dropped" {
    const alloc = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var ln: [1]Node = undefined;
    var lt: [1]Tab = undefined;
    var mn: [1]Node = undefined;
    var mt: [1]Tab = undefined;
    // The shell `sess-a` is on screen right now, in a window with a NEW key (a
    // Restore All rebuilt it, an adoption re-keyed it). The old record of the
    // same shell is still carried. Appending it would write `sess-a` into the
    // manifest twice, and the next launch would restore two windows onto one
    // shell.
    const live = [_]Window{reconcileWindow("now", "uuid-now", "sess-a", &ln, &lt)};
    const manifest = [_]Window{reconcileWindow("then", "uuid-then", "sess-a", &mn, &mt)};
    var carried = try carriedSet(alloc, &.{"uuid-then"});
    defer freeCarriedSet(alloc, &carried);

    const out = try mergeCarried(arena, alloc, &live, &manifest, &carried);
    try testing.expectEqual(@as(usize, 1), out.len);
    try testing.expectEqualStrings("now", out[0].id);
    // Adjudicated the same way a returning key is: it does not come back on the
    // next sync either.
    try testing.expectEqual(@as(usize, 0), carried.count());
}

test "T1684: two carried windows naming one session ride along once" {
    const alloc = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var an: [1]Node = undefined;
    var at: [1]Tab = undefined;
    var bn: [1]Node = undefined;
    var bt: [1]Tab = undefined;
    var cn: [1]Node = undefined;
    var ct: [1]Tab = undefined;
    const manifest = [_]Window{
        reconcileWindow("first", "uuid-1", "sess-a", &an, &at),
        reconcileWindow("second", "uuid-2", "sess-a", &bn, &bt),
        reconcileWindow("other", "uuid-3", "sess-b", &cn, &ct),
    };
    var carried = try carriedSet(alloc, &.{ "uuid-1", "uuid-2", "uuid-3" });
    defer freeCarriedSet(alloc, &carried);

    const out = try mergeCarried(arena, alloc, &.{}, &manifest, &carried);
    try testing.expectEqual(@as(usize, 2), out.len);
    try testing.expectEqualStrings("first", out[0].id);
    try testing.expectEqualStrings("other", out[1].id);
    try testing.expectEqual(@as(usize, 2), carried.count());
}

test "T1684: a carried window with no sessions is unaffected by the session rule" {
    const alloc = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var ln: [1]Node = undefined;
    var lt: [1]Tab = undefined;
    var mn: [1]Node = undefined;
    var mt: [1]Tab = undefined;
    // A viewer-only window claims no session at all (`sessionIds` is empty for
    // it), so it must keep riding along — the rule above is about a shell being
    // in two places, and this window holds none.
    const live = [_]Window{reconcileWindow("blank", "uuid-live", null, &ln, &lt)};
    const manifest = [_]Window{reconcileWindow("viewers", "uuid-v", null, &mn, &mt)};
    var carried = try carriedSet(alloc, &.{"uuid-v"});
    defer freeCarriedSet(alloc, &carried);

    const out = try mergeCarried(arena, alloc, &live, &manifest, &carried);
    try testing.expectEqual(@as(usize, 2), out.len);
    try testing.expectEqualStrings("viewers", out[1].id);
    try testing.expectEqual(@as(usize, 1), carried.count());
}

// -- pairWindows (T343) -------------------------------------------------------

test "T343: pairing follows the uuid when the live walk is reordered" {
    const alloc = testing.allocator;
    var an: [1]Node = undefined;
    var at: [1]Tab = undefined;
    var bn: [1]Node = undefined;
    var bt: [1]Tab = undefined;
    var cn: [1]Node = undefined;
    var ct: [1]Tab = undefined;
    // The capture, in the order the capture walk saw them.
    const captured = [_]Window{
        reconcileWindow("win-0", "uuid-a", "sess-a", &an, &at),
        reconcileWindow("win-1", "uuid-b", "sess-b", &bn, &bt),
        reconcileWindow("win-2", "uuid-c", "sess-c", &cn, &ct),
    };

    // …and the live list as the rebuild walk finds it: the middle window closed
    // while the re-dial blocked and the survivors shifted up. A positional join
    // would hand window C's tree to B; the key does not move.
    const live = [_][]const u8{ "uuid-a", "uuid-c" };
    const pairing = try pairWindows(alloc, &captured, &live);
    defer alloc.free(pairing);

    try testing.expectEqual(@as(usize, 2), pairing.len);
    try testing.expectEqual(@as(?usize, 0), pairing[0]);
    try testing.expectEqual(@as(?usize, 2), pairing[1]);
}

test "T343: a live window the capture never saw is skipped, not mispaired" {
    const alloc = testing.allocator;
    var an: [1]Node = undefined;
    var at: [1]Tab = undefined;
    const captured = [_]Window{reconcileWindow("win-0", "uuid-a", "sess-a", &an, &at)};

    // `uuid-new` was created after the capture (or is a quick terminal, or a
    // cross-machine window — everything the capture filters out looks the same
    // from here, which is the point of dropping the hand-copied skip rule).
    const live = [_][]const u8{ "uuid-new", "uuid-a" };
    const pairing = try pairWindows(alloc, &captured, &live);
    defer alloc.free(pairing);

    try testing.expect(pairing[0] == null);
    try testing.expectEqual(@as(?usize, 0), pairing[1]);
}

test "T343: a captured window is handed out at most once" {
    const alloc = testing.allocator;
    var an: [1]Node = undefined;
    var at: [1]Tab = undefined;
    const captured = [_]Window{reconcileWindow("win-0", "uuid-dup", "sess-a", &an, &at)};

    const live = [_][]const u8{ "uuid-dup", "uuid-dup" };
    const pairing = try pairWindows(alloc, &captured, &live);
    defer alloc.free(pairing);

    try testing.expectEqual(@as(?usize, 0), pairing[0]);
    // The second claimant is skipped rather than rebuilt from a tree that is
    // already someone else's.
    try testing.expect(pairing[1] == null);
}

test "T343: an empty capture pairs nothing and an empty live walk is empty" {
    const alloc = testing.allocator;
    var an: [1]Node = undefined;
    var at: [1]Tab = undefined;
    const captured = [_]Window{reconcileWindow("win-0", "uuid-a", "sess-a", &an, &at)};

    const live = [_][]const u8{"uuid-a"};
    const none = try pairWindows(alloc, &.{}, &live);
    defer alloc.free(none);
    try testing.expectEqual(@as(usize, 1), none.len);
    try testing.expect(none[0] == null);

    const empty = try pairWindows(alloc, &captured, &.{});
    defer alloc.free(empty);
    try testing.expectEqual(@as(usize, 0), empty.len);
}

test "T343: a pre-T338 capture with no uuid still pairs on its id" {
    const alloc = testing.allocator;
    var an: [1]Node = undefined;
    var at: [1]Tab = undefined;
    const captured = [_]Window{reconcileWindow("window-1", null, "sess-a", &an, &at)};

    const live = [_][]const u8{"window-1"};
    const pairing = try pairWindows(alloc, &captured, &live);
    defer alloc.free(pairing);
    try testing.expectEqual(@as(?usize, 0), pairing[0]);
}

// -- pairTabs (T1048) ---------------------------------------------------------

/// A captured tab with the given uuid and a one-leaf tree, for the pairing
/// tests below. The nodes never matter here — only the key does.
fn pairTestTab(uuid: ?[]const u8, nodes: []Node) Tab {
    nodes[0] = .{ .leaf = .{} };
    return .{ .nodes = nodes, .uuid = uuid };
}

test "T1048: tab pairing follows the uuid when a tab closes mid-recovery" {
    const alloc = testing.allocator;
    var an: [1]Node = undefined;
    var bn: [1]Node = undefined;
    var cn: [1]Node = undefined;
    // Three single-pane tabs — the case `capturedNodeShapes` cannot tell apart,
    // which is why the shape check was never the backstop it looked like.
    const captured = [_]Tab{
        pairTestTab("tab-a", &an),
        pairTestTab("tab-b", &bn),
        pairTestTab("tab-c", &cn),
    };

    // The middle tab was closed while `reconnectForRecovery` blocked, so the
    // survivors shifted up. A positional join would rebuild C from B's tree.
    const live = [_][]const u8{ "tab-a", "tab-c" };
    const pairing = try pairTabs(alloc, &captured, &live);
    defer alloc.free(pairing);

    try testing.expectEqual(@as(usize, 2), pairing.len);
    try testing.expectEqual(@as(?usize, 0), pairing[0]);
    try testing.expectEqual(@as(?usize, 2), pairing[1]);
}

test "T1048: a tab opened after the capture is skipped, not mispaired" {
    const alloc = testing.allocator;
    var an: [1]Node = undefined;
    const captured = [_]Tab{pairTestTab("tab-a", &an)};

    const live = [_][]const u8{ "tab-new", "tab-a" };
    const pairing = try pairTabs(alloc, &captured, &live);
    defer alloc.free(pairing);

    try testing.expect(pairing[0] == null);
    try testing.expectEqual(@as(?usize, 0), pairing[1]);
}

test "T1048: a reordered tab keeps its own tree" {
    const alloc = testing.allocator;
    var an: [1]Node = undefined;
    var bn: [1]Node = undefined;
    const captured = [_]Tab{
        pairTestTab("tab-a", &an),
        pairTestTab("tab-b", &bn),
    };

    // Dragged into the other order between the two walks.
    const live = [_][]const u8{ "tab-b", "tab-a" };
    const pairing = try pairTabs(alloc, &captured, &live);
    defer alloc.free(pairing);

    try testing.expectEqual(@as(?usize, 1), pairing[0]);
    try testing.expectEqual(@as(?usize, 0), pairing[1]);
}

test "T1048: a captured tab is handed out at most once" {
    const alloc = testing.allocator;
    var an: [1]Node = undefined;
    const captured = [_]Tab{pairTestTab("tab-dup", &an)};

    const live = [_][]const u8{ "tab-dup", "tab-dup" };
    const pairing = try pairTabs(alloc, &captured, &live);
    defer alloc.free(pairing);

    try testing.expectEqual(@as(?usize, 0), pairing[0]);
    try testing.expect(pairing[1] == null);
}

test "T1048: a pre-T1048 capture with no tab uuid pairs nothing" {
    const alloc = testing.allocator;
    var an: [1]Node = undefined;
    const captured = [_]Tab{pairTestTab(null, &an)};

    // An identity-less captured tab must never match, including against a live
    // tab whose own key is somehow empty — otherwise "no identity" would pair
    // with "no identity" and reintroduce the positional guess.
    const live = [_][]const u8{ "tab-a", "" };
    const pairing = try pairTabs(alloc, &captured, &live);
    defer alloc.free(pairing);

    try testing.expect(pairing[0] == null);
    try testing.expect(pairing[1] == null);
}

// -- pairLeaves (T1071) -------------------------------------------------------

test "T1071: leaf pairing follows the pane id through a swapped split" {
    const alloc = testing.allocator;
    // split(left, right) captured; the two leaves were swapped mid-recovery, so
    // the live tree has the SAME shape — which is all the shape check compares —
    // with the panes exchanged. A positional join hands each the other's shell.
    const captured = [_]Node{
        .{ .split = .{ .layout = "horizontal", .ratio = 0.5, .left = 1, .right = 2 } },
        .{ .leaf = .{ .session_id = "sess-left", .pane_id = "pane-left" } },
        .{ .leaf = .{ .session_id = "sess-right", .pane_id = "pane-right" } },
    };
    const live = [_][]const u8{ "", "pane-right", "pane-left" };
    const pairing = try pairLeaves(alloc, &captured, &live);
    defer alloc.free(pairing);

    try testing.expectEqual(@as(usize, 3), pairing.len);
    try testing.expect(pairing[0] == null);
    try testing.expectEqual(@as(?usize, 2), pairing[1]);
    try testing.expectEqual(@as(?usize, 1), pairing[2]);
}

test "T1071: an id-less captured leaf pairs nothing, never its index" {
    const alloc = testing.allocator;
    // A leaf whose OPEN was still in flight at capture time has no id. It must
    // pair with nothing, including a live leaf whose own key is somehow empty —
    // otherwise "no identity" would pair with "no identity" by position.
    const captured = [_]Node{
        .{ .split = .{ .layout = "vertical", .ratio = 0.5, .left = 1, .right = 2 } },
        .{ .leaf = .{ .session_id = "sess-a", .pane_id = "pane-a" } },
        .{ .leaf = .{ .session_id = "sess-b" } },
    };
    const live = [_][]const u8{ "", "pane-a", "" };
    const pairing = try pairLeaves(alloc, &captured, &live);
    defer alloc.free(pairing);

    try testing.expectEqual(@as(?usize, 1), pairing[1]);
    try testing.expect(pairing[2] == null);
}

test "T1071: a pane born after the capture is left alone" {
    const alloc = testing.allocator;
    const captured = [_]Node{
        .{ .leaf = .{ .session_id = "sess-a", .pane_id = "pane-a" } },
    };
    const live = [_][]const u8{ "pane-new", "pane-a" };
    const pairing = try pairLeaves(alloc, &captured, &live);
    defer alloc.free(pairing);

    try testing.expect(pairing[0] == null);
    try testing.expectEqual(@as(?usize, 0), pairing[1]);
}

test "T1071: leafKey is empty for a split node and an id-less leaf" {
    try testing.expectEqualStrings("", leafKey(.{ .split = .{ .layout = "horizontal", .ratio = 0.5, .left = 1, .right = 2 } }));
    try testing.expectEqualStrings("", leafKey(.{ .leaf = .{} }));
    try testing.expectEqualStrings("p", leafKey(.{ .leaf = .{ .pane_id = "p" } }));
}

test "T1048: an empty capture pairs nothing and an empty live walk is empty" {
    const alloc = testing.allocator;
    var an: [1]Node = undefined;
    const captured = [_]Tab{pairTestTab("tab-a", &an)};

    const live = [_][]const u8{"tab-a"};
    const none = try pairTabs(alloc, &.{}, &live);
    defer alloc.free(none);
    try testing.expectEqual(@as(usize, 1), none.len);
    try testing.expect(none[0] == null);

    const empty = try pairTabs(alloc, &captured, &.{});
    defer alloc.free(empty);
    try testing.expectEqual(@as(usize, 0), empty.len);
}

fn setLayoutEnvForTest(name: []const u8, value: ?[]const u8) !void {
    if (comptime builtin.os.tag != .windows) return;
    const w32 = @import("win32.zig");
    var name_buf: [128]u16 = undefined;
    var value_buf: [128]u16 = undefined;
    const nl = try std.unicode.utf8ToUtf16Le(&name_buf, name);
    name_buf[nl] = 0;
    var val_ptr: ?[*:0]const u16 = null;
    if (value) |v| {
        const vl = try std.unicode.utf8ToUtf16Le(&value_buf, v);
        value_buf[vl] = 0;
        val_ptr = value_buf[0..vl :0].ptr;
    }
    if (w32.SetEnvironmentVariableW(name_buf[0..nl :0].ptr, val_ptr) == 0) return error.SetEnvFailed;
}

test "T691: the manifest follows the lineage, and without one is byte-for-byte what it was" {
    // The manifest is the second thing a launch restores from (the agent's
    // layout-blob store is the first), so a lineage that forks the agent and
    // not this file leaves two sandboxes sharing one restore state - and the
    // clean-slate delete of one throws away what the other is describing.
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    const alloc = std.testing.allocator;

    try setLayoutEnvForTest(agent_lineage.env_var, null);
    const base = layoutPath(alloc) orelse return error.SkipZigTest;
    defer alloc.free(base);
    const legacy = if (builtin.mode == .Debug) "session-layout-debug.json" else "session-layout.json";
    try std.testing.expect(std.mem.endsWith(u8, base, legacy));

    try setLayoutEnvForTest(agent_lineage.env_var, "sbx1");
    defer setLayoutEnvForTest(agent_lineage.env_var, null) catch {};
    const one = layoutPath(alloc) orelse return error.SkipZigTest;
    defer alloc.free(one);
    const suffixed = if (builtin.mode == .Debug)
        "session-layout-debug-sbx1.json"
    else
        "session-layout-sbx1.json";
    try std.testing.expect(std.mem.endsWith(u8, one, suffixed));

    // Two sandboxes share nothing, which is the coexistence claim.
    try setLayoutEnvForTest(agent_lineage.env_var, "sbx2");
    const two = layoutPath(alloc) orelse return error.SkipZigTest;
    defer alloc.free(two);
    try std.testing.expect(!std.mem.eql(u8, one, two));

    // An unusable value is NOT a lineage: it falls back to the shared name
    // rather than inventing a nameless one.
    try setLayoutEnvForTest(agent_lineage.env_var, "");
    const empty = layoutPath(alloc) orelse return error.SkipZigTest;
    defer alloc.free(empty);
    try std.testing.expectEqualStrings(base, empty);
}

test "T3187: a saved window's tabs become windows, the active one keeping the window's identity" {
    const tabs = [_]Tab{ .{ .uuid = "t0" }, .{ .uuid = "t1" }, .{ .uuid = "t2" } };
    const win: Window = .{
        .id = "w",
        .uuid = "layout-key",
        .ipc_name = "work",
        .title_override = "Pinned",
        .desk_variant = 7,
        .last_focused_ms = 50,
        .frontmost = true,
        .frame = .{ .x = 10, .y = 20, .w = 300, .h = 200 },
        .active_tab = 1,
        .tabs = &tabs,
    };
    const act = tabAsWindow(win, 1);
    try testing.expectEqual(@as(usize, 1), act.tabs.len);
    try testing.expectEqualStrings("t1", act.tabs[0].uuid.?);
    try testing.expectEqual(@as(u32, 0), act.active_tab);
    try testing.expectEqualStrings("layout-key", act.uuid.?);
    try testing.expectEqualStrings("work", act.ipc_name.?);
    try testing.expectEqualStrings("Pinned", act.title_override.?);
    try testing.expect(isFront(act));
    try testing.expectEqual(@as(?i64, 50), act.last_focused_ms);

    const other = tabAsWindow(win, 2);
    try testing.expectEqualStrings("t2", other.tabs[0].uuid.?);
    try testing.expectEqual(@as(?[]const u8, null), other.uuid);
    try testing.expectEqual(@as(?[]const u8, null), other.ipc_name);
    try testing.expectEqual(@as(?[]const u8, null), other.title_override);
    try testing.expectEqual(@as(?u64, null), other.desk_variant);
    try testing.expect(!isFront(other));
    try testing.expectEqual(@as(?i64, null), other.last_focused_ms);
    // Every one of them comes back at the window's frame.
    try testing.expectEqual(@as(i32, 300), other.frame.?.w);

    // An out-of-range active_tab clamps to the last tab.
    var clamp = win;
    clamp.active_tab = 9;
    try testing.expectEqual(@as(usize, 2), activeTabIndex(clamp));
    try testing.expectEqualStrings("layout-key", tabAsWindow(clamp, 2).uuid.?);
}

test "T3187: in single mode the workspace on show is the front, whatever the stamps say" {
    var wins = [_]Window{
        .{ .id = "a", .last_focused_ms = 900, .frontmost = true },
        .{ .id = "b", .last_focused_ms = 100 },
        .{ .id = "c" },
    };
    // A switch to an unstamped workspace inside the one window: it is in front.
    markFrontmostOnShow(&wins, 2);
    try testing.expect(!isFront(wins[0]) and !isFront(wins[1]) and isFront(wins[2]));
    markFrontmostOnShow(&wins, 1);
    try testing.expect(!isFront(wins[0]) and isFront(wins[1]) and !isFront(wins[2]));
    // Separate mode (no workspace on show) and an out-of-range index fall
    // back to the stamps.
    markFrontmostOnShow(&wins, null);
    try testing.expect(isFront(wins[0]) and !isFront(wins[1]) and !isFront(wins[2]));
    markFrontmostOnShow(&wins, 7);
    try testing.expect(isFront(wins[0]) and !isFront(wins[2]));
}

test "T3137: the most recently focused window is marked frontmost, and the mark is additive" {
    var wins = [_]Window{
        .{ .id = "a", .last_focused_ms = 100 },
        .{ .id = "b", .last_focused_ms = 300, .frontmost = true },
        .{ .id = "c" },
        .{ .id = "d", .last_focused_ms = 200, .frontmost = true },
    };
    markFrontmost(&wins);
    try testing.expect(!isFront(wins[0]));
    try testing.expect(isFront(wins[1]));
    try testing.expect(!isFront(wins[2]));
    // A stale mark from an earlier capture is cleared, so there is one front.
    try testing.expect(!isFront(wins[3]));

    // Nothing ever focused: nothing is in front.
    var none = [_]Window{ .{ .id = "x" }, .{ .id = "y" } };
    markFrontmost(&none);
    try testing.expect(!isFront(none[0]) and !isFront(none[1]));

    // Only the front window writes the key; an older manifest reads as none.
    const body = try serialize(testing.allocator, .{ .windows = &wins });
    defer testing.allocator.free(body);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, body, "frontmost"));
    var parsed = try parse(testing.allocator, body);
    defer parsed.deinit();
    try testing.expect(isFront(parsed.value.windows[1]));
    try testing.expectEqual(@as(?bool, null), parsed.value.windows[0].frontmost);
}
