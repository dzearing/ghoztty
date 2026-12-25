//! Reading a **macOS-lineage** layout blob on Windows (T337).
//!
//! Cross-machine "Restore All" pulls a machine's window topology out of its
//! agent as opaque `GET_LAYOUTS` blobs. The agent never looks inside one
//! (`remote/agent/layout_meta.zig` — "the agent is DELIBERATELY
//! topology-agnostic"), so the blob's schema is a contract between two VIEWERS
//! — and the two viewers never shared one:
//!
//!   * **win32** pushes a `session_layout.Window`: snake_case keys, one blob per
//!     WINDOW, a FLAT `nodes` array whose splits carry `left`/`right` indices.
//!   * **macOS** pushes a `SessionLayoutManifest.Entry`: camelCase keys, one blob
//!     per TAB (tabs of one window share a `tabGroupID` and order themselves by
//!     `tabIndex`), and a NESTED `tree`.
//!
//! Until this module, a Windows viewer pointed at a Mac machine decoded nothing
//! and reported "nothing to restore" — the feature looked present and was not.
//! This module closes that direction by TRANSLATING on read.
//!
//! ## Why translate rather than agree on one schema
//!
//! An envelope or a shared schema only describes blobs written AFTER both
//! lineages ship it. The blobs already sitting in live agents carry no tag and
//! never will — an agent outlives the app that wrote them by design (see
//! docs/claude/sessions.md, "Agent contract & upgrade compatibility"). A reader that tolerates
//! the other lineage's shape is therefore required either way, so it is the
//! whole fix rather than half of one. Detection needs no tag: a macOS entry has
//! a `tree` object and no `tabs`, a win32 window has `tabs` and no `tree`.
//!
//! Nothing here writes anything: the win32 out-side blob is unchanged, the wire
//! protocol is unchanged, and the agent is untouched. The mirror direction (a
//! Mac viewer reading a win32 blob) is the Mac seat's half.
//!
//! ## Two deliberate losses
//!
//!   * **WP-D3 screen snapshots are dropped.** Mac's `layoutBlob` encodes the
//!     whole entry, snapshots included; win32's `serializeWindow` strips its own
//!     (see `layout_blobs.zig`, T413). A snapshot from another viewer would paint
//!     that viewer's screen into this pane and ATTACH at that viewer's stale
//!     offset, so the leaves this module produces never carry the pair.
//!   * **The window ORIGIN is a different coordinate system.** Cocoa measures
//!     y UP from the bottom-left of the primary screen; win32 measures it DOWN
//!     from the top-left. Since T623 a blob may carry `primaryScreenHeight` —
//!     the full height of the source machine's primary display, the one number
//!     the flip needs — and when it does, the origin converts exactly:
//!     `y_win = primaryScreenHeight - y_mac - h`, valid for every monitor of
//!     the source arrangement because both global spaces are anchored at the
//!     primary's full frame. (The formula is its own inverse, so the Mac seat
//!     reads our `primary_screen_height` with the same arithmetic — T622.)
//!     A blob WITHOUT the field — anything written before both seats shipped
//!     T622/T623 — keeps the old behavior: the origin is passed through
//!     verbatim, which lands the window vertically mirrored but on screen, and
//!     `restore_frame.reanchor` re-centers any window that lands on no monitor
//!     at all. Centering them all instead would stack every restored window on
//!     one spot, which is worse for the multi-window case this feature exists
//!     for. Size (width/height) translates exactly either way.

const std = @import("std");
const Allocator = std.mem.Allocator;

const restore_frame = @import("restore_frame.zig");
const session_layout = @import("session_layout.zig");
const tab_color = @import("tab_color.zig");
const window_placement = @import("window_placement.zig");

/// The DPI a macOS frame is measured at (T1979). Cocoa window frames are in
/// points, which are device-independent at 1/72 inch on paper but map 1:1 onto
/// win32 DIPs on screen (a 2x Retina point is two pixels, a 200% win32 DIP is
/// two pixels), so a Mac frame is a frame "captured at" 96 dpi.
pub const mac_points_dpi: u32 = 96;

/// Ceiling on the nodes one entry's tree may flatten to. `Split.left`/`right`
/// are `u16` indices, so this must stay well under 65535; a real window is a
/// handful of panes, and anything past this is a corrupt or hostile blob.
pub const max_nodes: usize = 4096;

/// Ceiling on tree recursion depth, so a pathologically nested blob costs an
/// error rather than the stack.
pub const max_depth: usize = 64;

/// One macOS manifest entry, already translated into win32 vocabulary: a single
/// TAB's flattened split tree plus the window-level fields the entry carries.
/// Grouped into windows by `groupIntoWindows`.
pub const Entry = struct {
    /// The entry's own UUID (`Entry.id`) — a manifest identity, NOT a session id.
    id: []const u8 = "",
    frame: ?session_layout.Frame = null,
    /// Shared by every entry of one native tab group; null for a standalone
    /// window.
    tab_group_id: ?[]const u8 = null,
    tab_index: i64 = 0,
    /// `Entry.titleOverride` — the user-set title of THIS tab.
    tab_title: ?[]const u8 = null,
    /// `Entry.windowTitleOverride` — the window-level pin, held by exactly one
    /// entry of a tab group.
    window_title: ?[]const u8 = null,
    /// `Entry.windowTitleSetByUser` (T2404): `window_title` is the user's.
    window_title_set_by_user: ?bool = null,
    ipc_name: ?[]const u8 = null,
    /// `Entry.deskVariant.seed` (T1832): the window's own gradient. Null is
    /// the default desk.
    desk_variant: ?u64 = null,
    /// `Entry.paneSidebarPinned` / `paneSidebarHidden` (T1847): the window's
    /// pane sidebar layout. Null when the blob predates them.
    pane_sidebar_pinned: ?bool = null,
    pane_sidebar_hidden: ?bool = null,
    /// `Entry.paneSidebarOrder` (T2302): that controller's sidebar list order,
    /// by stable pane id. Empty when the blob predates it or it was never set.
    pane_sidebar_order: []const []const u8 = &.{},
    /// `Entry.paneStack` (T3126, Mac a7fe3e9f8): the rows collapsed into
    /// blades and the focus history, by leaf position - the same keys and the
    /// same leaf order (`leaves()`, left before right) as win32's own
    /// `Tab.pane_stack`. Null when the blob predates it or is unreadable.
    pane_stack: ?session_layout.PaneStack = null,
    /// `Entry.frontmost` (T3137, Mac 3f772a2f0): this entry's window was the
    /// one in front. Null when the blob predates it or it was not.
    frontmost: ?bool = null,
    /// `Entry.tabColor` (T3176, Mac dd77885aa) as a `tab_color.TabColor` name.
    /// Null when absent, `none`, or out of range.
    tab_color: ?[]const u8 = null,
    /// The tree, flattened to win32's `nodes[0] = root` representation.
    nodes: []const session_layout.Node = &.{},
};

/// Whether `v` is a macOS-lineage layout blob. Shape alone decides it — see the
/// header on why no tag is available: an entry has a `tree` OBJECT and never a
/// `tabs` array, which is exactly the inverse of a win32 window.
pub fn looksLikeEntry(v: std.json.Value) bool {
    const obj = switch (v) {
        .object => |o| o,
        else => return false,
    };
    if (obj.get("tabs") != null) return false;
    const tree = obj.get("tree") orelse return false;
    return switch (tree) {
        .object => true,
        else => false,
    };
}

/// Translate one macOS entry. Every allocation lands in `arena`; every string is
/// BORROWED from `v` (whose own strings the caller already owns), so the result
/// lives exactly as long as the parsed value does.
///
/// Fails only on a tree that cannot be walked (not an object, a node that is
/// neither leaf nor split, a missing split child, or one past the size/depth
/// ceilings). A missing or unreadable scalar field falls back rather than
/// failing: the additive-evolution contract cuts both ways, and half a title is
/// not worth losing a window over.
pub fn parseEntry(arena: Allocator, v: std.json.Value) !Entry {
    const obj = switch (v) {
        .object => |o| o,
        else => return error.NotAnEntry,
    };
    const tree = obj.get("tree") orelse return error.NotAnEntry;

    var nodes: std.ArrayList(session_layout.Node) = .empty;
    errdefer nodes.deinit(arena);
    _ = try flatten(arena, tree, &nodes, 0);

    return .{
        .id = str(obj.get("id")) orelse "",
        .frame = frameFrom(obj.get("frame"), num(obj.get("primaryScreenHeight"))),
        .tab_group_id = str(obj.get("tabGroupID")),
        .tab_index = int(obj.get("tabIndex")) orelse 0,
        .tab_title = str(obj.get("titleOverride")),
        .window_title = str(obj.get("windowTitleOverride")),
        .window_title_set_by_user = boolean(obj.get("windowTitleSetByUser")),
        .ipc_name = str(obj.get("ipcName")),
        .desk_variant = deskSeed(obj.get("deskVariant")),
        .pane_sidebar_pinned = boolean(obj.get("paneSidebarPinned")),
        .pane_sidebar_hidden = boolean(obj.get("paneSidebarHidden")),
        .pane_sidebar_order = try strings(arena, obj.get("paneSidebarOrder")),
        .pane_stack = paneStack(arena, obj.get("paneStack")),
        .frontmost = if (boolean(obj.get("frontmost")) orelse false) true else null,
        .tab_color = tabColorName(obj.get("tabColor")),
        .nodes = try nodes.toOwnedSlice(arena),
    };
}

/// Group translated entries into windows the win32 restore can replay: entries
/// sharing a `tabGroupID` come back as tabs of ONE window in `tabIndex` order,
/// and an entry with no group is a standalone single-tab window. This mirrors
/// Mac's own rebuild (`SessionLayoutRestore.presentRestoredSessionWindows`),
/// which is what makes a Mac topology come back here shaped the way its owner
/// left it rather than as N loose windows.
///
/// Groups keep the order their FIRST entry appeared in, so the reply's order
/// survives. Entries whose tree flattened to nothing are dropped by the caller
/// before they get here.
pub fn groupIntoWindows(arena: Allocator, entries: []const Entry) ![]session_layout.Window {
    var groups: std.ArrayList(std.ArrayList(Entry)) = .empty;
    defer {
        for (groups.items) |*g| g.deinit(arena);
        groups.deinit(arena);
    }

    for (entries) |entry| {
        var placed = false;
        if (entry.tab_group_id) |gid| {
            for (groups.items) |*g| {
                const first = g.items[0];
                const other = first.tab_group_id orelse continue;
                if (std.mem.eql(u8, other, gid)) {
                    try g.append(arena, entry);
                    placed = true;
                    break;
                }
            }
        }
        if (placed) continue;
        var fresh: std.ArrayList(Entry) = .empty;
        try fresh.append(arena, entry);
        try groups.append(arena, fresh);
    }

    var out: std.ArrayList(session_layout.Window) = .empty;
    errdefer out.deinit(arena);
    for (groups.items, 0..) |*g, gi| {
        // Stable, so entries that share a tabIndex (or a blob written before the
        // field existed) keep the reply's order rather than shuffling.
        std.sort.insertion(Entry, g.items, {}, lessByTabIndex);

        const tabs = try arena.alloc(session_layout.Tab, g.items.len);
        var frame: ?session_layout.Frame = null;
        var window_title: ?[]const u8 = null;
        var window_title_set_by_user: ?bool = null;
        var ipc_name: ?[]const u8 = null;
        var desk_variant: ?u64 = null;
        var sidebar_pinned: ?bool = null;
        var sidebar_hidden: ?bool = null;
        var sidebar_order: std.ArrayList([]const u8) = .empty;
        var frontmost: ?bool = null;
        for (g.items, 0..) |entry, ti| {
            // Mac marks the window, and a tab sibling of the front tab is the
            // same window: any entry speaks for the group.
            if (entry.frontmost != null) frontmost = true;
            tabs[ti] = .{
                .nodes = entry.nodes,
                .title = entry.tab_title,
                .color = entry.tab_color,
                .active = ti == 0,
                .pane_stack = entry.pane_stack,
            };
            // A tab sibling inherits the group's frame, so the first entry that
            // has one wins (Mac stores it on the group's window, not per tab).
            if (frame == null) frame = entry.frame;
            // The bit belongs to the entry holding the pin.
            if (window_title == null) {
                window_title = entry.window_title;
                if (window_title != null) window_title_set_by_user = entry.window_title_set_by_user;
            }
            if (ipc_name == null) ipc_name = entry.ipc_name;
            if (desk_variant == null) desk_variant = entry.desk_variant;
            // Mac records the sidebar per controller, which every tab of a
            // group shares, so any entry speaks for the group.
            if (sidebar_pinned == null) sidebar_pinned = entry.pane_sidebar_pinned;
            if (sidebar_hidden == null) sidebar_hidden = entry.pane_sidebar_hidden;
            // Every tab of a group is a Mac controller with an order of its own;
            // pane ids are unique, so one window list is all of them in tab order.
            try sidebar_order.appendSlice(arena, entry.pane_sidebar_order);
        }

        try out.append(arena, .{
            .id = try windowId(arena, ipc_name, g.items[0].id, gi),
            // `uuid` is deliberately left null: it keys the agent's blob store,
            // and adopting the Mac window's identity here would let this rebuilt
            // copy overwrite the original's blob on the next push.
            .frame = frame,
            // T1979: a Mac frame is in POINTS, and a point is a DIP - 96 dpi
            // in win32 terms - whatever the source display's backing scale.
            // Saying so lets the restore convert the size to the monitor the
            // window lands on; without it a 200% display took the points as
            // pixels and opened every Mac window at half size.
            .frame_dpi = if (frame != null) mac_points_dpi else null,
            .title_override = window_title,
            .title_set_by_user = window_title_set_by_user,
            .ipc_name = ipc_name,
            .active_tab = 0,
            .tabs = tabs,
            .desk_variant = desk_variant,
            .pane_sidebar_pinned = sidebar_pinned,
            .pane_sidebar_hidden = sidebar_hidden,
            .pane_sidebar_order = if (sidebar_order.items.len == 0) null else sidebar_order.items,
            .frontmost = frontmost,
        });
    }
    return out.toOwnedSlice(arena);
}

/// `Entry.paneStack`, or null when absent or not the shape this build reads:
/// half a stack state is not worth a window, and without it every row lays
/// out side by side, as it did before.
fn paneStack(arena: Allocator, v: ?std.json.Value) ?session_layout.PaneStack {
    const value = v orelse return null;
    if (value != .object) return null;
    return std.json.parseFromValueLeaky(session_layout.PaneStack, arena, value, .{
        .ignore_unknown_fields = true,
    }) catch null;
}

fn lessByTabIndex(_: void, a: Entry, b: Entry) bool {
    return a.tab_index < b.tab_index;
}

/// The window's within-reply name: its IPC name when it has one, else the
/// entry's own uuid, else a positional fallback — the same precedence
/// `session_layout.Window.id` documents for the win32 side.
fn windowId(arena: Allocator, ipc_name: ?[]const u8, entry_id: []const u8, index: usize) ![]const u8 {
    if (ipc_name) |n| if (n.len > 0) return n;
    if (entry_id.len > 0) return entry_id;
    return std.fmt.allocPrint(arena, "mac-window-{d}", .{index});
}

// =============================================================================
// Tree walking
// =============================================================================

/// Append `v`'s subtree to `out` and return the index it took. Splits reserve
/// their own slot BEFORE recursing, so `nodes[0]` is the root and a child index
/// is always greater than its parent's — the invariant the win32 rebuild reads.
fn flatten(
    arena: Allocator,
    v: std.json.Value,
    out: *std.ArrayList(session_layout.Node),
    depth: usize,
) !u16 {
    if (depth > max_depth) return error.TreeTooDeep;
    const obj = switch (v) {
        .object => |o| o,
        else => return error.MalformedTree,
    };

    if (unwrapCase(obj.get("leaf"))) |leaf_val| {
        const idx = try reserve(arena, out);
        out.items[idx].leaf = leafFrom(leaf_val);
        return idx;
    }

    if (unwrapCase(obj.get("split"))) |split_val| {
        const sobj = switch (split_val) {
            .object => |o| o,
            else => return error.MalformedTree,
        };
        const idx = try reserve(arena, out);
        const left = try flatten(arena, sobj.get("left") orelse return error.MalformedTree, out, depth + 1);
        const right = try flatten(arena, sobj.get("right") orelse return error.MalformedTree, out, depth + 1);
        out.items[idx].split = .{
            .layout = layoutName(str(sobj.get("direction"))),
            .ratio = ratioFrom(sobj.get("ratio")),
            .left = left,
            .right = right,
        };
        return idx;
    }

    return error.MalformedTree;
}

fn reserve(arena: Allocator, out: *std.ArrayList(session_layout.Node)) !u16 {
    if (out.items.len >= max_nodes) return error.TreeTooLarge;
    const idx: u16 = @intCast(out.items.len);
    try out.append(arena, .{});
    return idx;
}

/// Unwrap Swift's synthesized enum payload. `JSONEncoder` writes a case with one
/// unlabeled associated value as `{"leaf":{"_0":{…}}}` (SE-0295), so the real
/// object is one level down — but the plain `{"leaf":{…}}` spelling is accepted
/// too, exactly as the E2E harness's reader does
/// (`scripts/e2e/session-persistence.py`), so a hand-written or future-shaped
/// blob still reads.
fn unwrapCase(v: ?std.json.Value) ?std.json.Value {
    const val = v orelse return null;
    const obj = switch (val) {
        .null => return null,
        .object => |o| o,
        else => return val,
    };
    if (obj.get("_0")) |inner| return inner;
    return val;
}

/// One pane. The WP-D3 pair (`screenSnapshot`/`screenSnapshotOffset`) is
/// deliberately NOT mapped — see the header.
fn leafFrom(v: std.json.Value) session_layout.Leaf {
    const obj = switch (v) {
        .object => |o| o,
        else => return .{},
    };
    return .{
        .session_id = str(obj.get("sessionID")),
        .title = str(obj.get("title")),
        .ipc_name = str(obj.get("ipcName")),
        // T752: where the pane was working, for the leaves that have to OPEN a
        // fresh shell rather than re-attach. A Mac-lineage blob describes
        // sessions running on THAT machine, so its POSIX path is native to the
        // agent this restore opens against — the same rule the win32 side
        // records under. Absent in every blob written before the Mac seat adds
        // the field, which is simply today's behavior.
        .working_directory = str(obj.get("workingDirectory")),
        // Mac's surface uuid IS the pane's stable ghoztty-owned id — the value
        // baked into the still-running shell as `$GHOZTTY_PANE_ID`. It has to
        // round-trip or the re-attached pane cannot address itself.
        .pane_id = str(obj.get("surfaceID")),
        .banner = str(obj.get("banner")),
        .kind = str(obj.get("kind")),
        .viewer_location = str(obj.get("viewerLocation")),
        .viewer_home_location = str(obj.get("viewerHomeLocation")),
        .viewer_origin_directory = str(obj.get("viewerOriginDirectory")),
        // T1838: the pane's place in its window's stash (0 = top). A stash is
        // layout, so it follows the layout across machines like the banner.
        .stash_index = if (int(obj.get("stashIndex"))) |i| std.math.cast(u32, i) else null,
        // T3176 (Mac dd77885aa): a title the user typed comes back pinned, and
        // the pane keeps its tint. Mac writes the tint `#RRGGBB`, which the
        // restore parses case-blind; `true` is the only value of the flag.
        .title_set_by_user = if (boolean(obj.get("titleSetByUser")) orelse false) true else null,
        .tint = str(obj.get("tint")),
        // T4306 (Mac 1a796976b1 `Leaf.paneTab`): the pane's tab group in its
        // place. A Mac entry is one win32 tab, and Mac's group numbers are
        // per entry, so they carry across as they are.
        .pane_tab = paneTabFrom(obj.get("paneTab")),
    };
}

/// Mac's `PaneTab {group, index, active?}`. Anything malformed - not an
/// object, a missing or negative number - is no tab: the pane comes back on
/// show, side by side, which is what an older app does with the field.
fn paneTabFrom(v: ?std.json.Value) ?session_layout.PaneTab {
    const obj = switch (v orelse return null) {
        .object => |o| o,
        else => return null,
    };
    const g = std.math.cast(u32, int(obj.get("group")) orelse return null) orelse return null;
    const i = std.math.cast(u32, int(obj.get("index")) orelse return null) orelse return null;
    return .{
        .group = g,
        .index = i,
        .active = if (boolean(obj.get("active")) orelse false) true else null,
    };
}

/// Mac's `Entry.tabColor` (T3176, dd77885aa) as win32's tab color name. Mac
/// encodes `TerminalTabColor` by raw value, and `tab_color.TabColor` mirrors
/// that enum in the same order; 0 (`none`) and anything out of range are no
/// color.
fn tabColorName(v: ?std.json.Value) ?[]const u8 {
    const raw = int(v) orelse return null;
    if (raw <= 0 or raw >= tab_color.count) return null;
    return @tagName(@as(tab_color.TabColor, @enumFromInt(raw)));
}

// =============================================================================
// Scalars
// =============================================================================

/// A present, non-empty string, else null. Empty is folded into absent on
/// purpose: an empty `sessionID` is not something to attach to, and an empty
/// title is not a title.
fn str(v: ?std.json.Value) ?[]const u8 {
    const val = v orelse return null;
    return switch (val) {
        .string => |s| if (s.len == 0) null else s,
        else => null,
    };
}

/// Mac's `PaneDeskVariant` (`{"seed": <UInt64>}`) as its seed (T1832). A
/// seed past `i64` arrives as a number string, which is most of them: Mac
/// draws from the whole `1...UInt64.max`. Anything else - absent, zero,
/// negative, fractional - is no variant.
fn deskSeed(v: ?std.json.Value) ?u64 {
    const obj = switch (v orelse return null) {
        .object => |o| o,
        else => return null,
    };
    const seed: u64 = switch (obj.get("seed") orelse return null) {
        .integer => |i| if (i > 0) @intCast(i) else return null,
        .number_string => |s| std.fmt.parseInt(u64, s, 10) catch return null,
        else => return null,
    };
    return if (seed == 0) null else seed;
}

/// A JSON boolean, else null (T1847): Swift's `Bool?` encodes as `true` /
/// `false` or not at all.
/// A JSON array of strings, borrowed; anything else (or a non-string member)
/// is skipped rather than failing the entry.
fn strings(arena: Allocator, v: ?std.json.Value) ![]const []const u8 {
    const arr = switch (v orelse return &.{}) {
        .array => |a| a,
        else => return &.{},
    };
    var out: std.ArrayList([]const u8) = .empty;
    for (arr.items) |item| if (str(item)) |s| try out.append(arena, s);
    return out.toOwnedSlice(arena);
}

fn boolean(v: ?std.json.Value) ?bool {
    return switch (v orelse return null) {
        .bool => |b| b,
        else => null,
    };
}

fn int(v: ?std.json.Value) ?i64 {
    const val = v orelse return null;
    return switch (val) {
        .integer => |i| i,
        .float => |f| if (std.math.isFinite(f)) @intFromFloat(std.math.clamp(f, -1e15, 1e15)) else null,
        else => null,
    };
}

fn num(v: ?std.json.Value) ?f64 {
    const val = v orelse return null;
    return switch (val) {
        .integer => |i| @floatFromInt(i),
        .float => |f| if (std.math.isFinite(f)) f else null,
        .number_string => |s| std.fmt.parseFloat(f64, s) catch null,
        else => null,
    };
}

/// Mac's `{x, y, width, height}` doubles as a win32 `Frame`. A frame with no
/// usable SIZE is dropped outright — a zero-extent window restores invisible and
/// reports success.
///
/// `primary_h` is the blob's `primaryScreenHeight` (T623): the full height of
/// the SOURCE machine's primary display, in the same units as the frame. When
/// it is present and sane, the ORIGIN converts out of Cocoa's bottom-up y with
/// the flip about the primary's top edge — `y_win = primary_h - y - h` — which
/// is exact for every monitor of the source arrangement. Absent or degenerate
/// (a pre-T622 Mac, or a garbled value), the origin is passed through
/// unconverted exactly as before (header). The x axis is shared between the two
/// conventions and never converts.
fn frameFrom(v: ?std.json.Value, primary_h: ?f64) ?session_layout.Frame {
    const obj = switch (v orelse return null) {
        .object => |o| o,
        else => return null,
    };
    const w = num(obj.get("width")) orelse return null;
    const h = num(obj.get("height")) orelse return null;
    if (w <= 0 or h <= 0) return null;
    const y_mac = num(obj.get("y")) orelse 0;
    const y: f64 = if (primary_h) |ph|
        if (ph > 0) ph - y_mac - h else y_mac
    else
        y_mac;
    return .{
        .x = toI32(num(obj.get("x")) orelse 0),
        .y = toI32(y),
        .w = toI32(w),
        .h = toI32(h),
    };
}

/// Saturating f64 → i32. A blob is not a trusted input, and `@intFromFloat` on
/// an out-of-range value is illegal behavior, not a wrap.
fn toI32(v: f64) i32 {
    if (!std.math.isFinite(v)) return 0;
    const limit = 1_000_000.0;
    return @intFromFloat(@round(std.math.clamp(v, -limit, limit)));
}

/// `"vertical"` stays vertical; anything else — including an absent or garbled
/// direction — is horizontal, which is the core `SplitTree.Split.Layout` default
/// spelling both lineages write. Returned as a static string, so it outlives any
/// arena.
fn layoutName(direction: ?[]const u8) []const u8 {
    const d = direction orelse return "horizontal";
    return if (std.mem.eql(u8, d, "vertical")) "vertical" else "horizontal";
}

/// The left/top child's share. Out-of-range or absent falls back to an even
/// split rather than a degenerate pane the user cannot see or grab.
fn ratioFrom(v: ?std.json.Value) f32 {
    const r = num(v) orelse return 0.5;
    if (!(r > 0.0 and r < 1.0)) return 0.5;
    return @floatCast(r);
}

// =============================================================================
// Tests
// =============================================================================

const testing = std.testing;

/// Parse `bytes` and translate it, asserting it was recognized as a Mac entry.
fn translate(arena: Allocator, bytes: []const u8) !Entry {
    const v = try std.json.parseFromSliceLeaky(std.json.Value, arena, bytes, .{
        .allocate = .alloc_always,
    });
    try testing.expect(looksLikeEntry(v));
    return parseEntry(arena, v);
}

/// A real-shaped two-pane Mac blob: one horizontal split over two terminal
/// leaves, encoded the way `JSONEncoder` writes the indirect enum.
const two_pane_blob =
    \\{"id":"1D0A0B0C-0000-4000-8000-000000000001",
    \\ "frame":{"x":120,"y":300,"width":1440,"height":900},
    \\ "titleOverride":"editor","ipcName":"dev","tabIndex":0,
    \\ "tree":{"split":{"_0":{"direction":"vertical","ratio":0.25,
    \\   "left":{"leaf":{"_0":{"sessionID":"aaaa","title":"left","surfaceID":"pane-a"}}},
    \\   "right":{"leaf":{"_0":{"sessionID":"bbbb","ipcName":"logs"}}}}}}}
;

test "T337: a macOS blob is recognized by shape and a win32 one is not" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const mac = try std.json.parseFromSliceLeaky(std.json.Value, arena, two_pane_blob, .{});
    try testing.expect(looksLikeEntry(mac));

    // The win32 shape: `tabs`, never `tree`.
    const win = try std.json.parseFromSliceLeaky(std.json.Value, arena,
        \\{"id":"win-0","tabs":[{"nodes":[{"leaf":{"session_id":"a"}}]}]}
    , .{});
    try testing.expect(!looksLikeEntry(win));

    // Neither shape: a scalar, an array, an empty object, a `tree` that is not
    // an object. All must be left for the win32 decoder to reject.
    for ([_][]const u8{ "7", "\"x\"", "[]", "{}", "{\"tree\":null}", "{\"tree\":3}" }) |bytes| {
        const v = try std.json.parseFromSliceLeaky(std.json.Value, arena, bytes, .{});
        try testing.expect(!looksLikeEntry(v));
    }

    // A blob carrying BOTH is a win32 window: `tabs` is what its rebuild reads.
    const both = try std.json.parseFromSliceLeaky(std.json.Value, arena,
        \\{"tabs":[],"tree":{"leaf":{"_0":{}}}}
    , .{});
    try testing.expect(!looksLikeEntry(both));
}

test "T337: a nested Mac tree flattens to win32's indexed nodes array" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const entry = try translate(arena, two_pane_blob);
    try testing.expectEqualStrings("1D0A0B0C-0000-4000-8000-000000000001", entry.id);
    try testing.expectEqualStrings("dev", entry.ipc_name.?);
    try testing.expectEqualStrings("editor", entry.tab_title.?);
    try testing.expect(entry.window_title == null);
    try testing.expect(entry.tab_group_id == null);

    // Size translates exactly; the origin rides through unconverted.
    try testing.expectEqual(@as(i32, 1440), entry.frame.?.w);
    try testing.expectEqual(@as(i32, 900), entry.frame.?.h);
    try testing.expectEqual(@as(i32, 120), entry.frame.?.x);
    try testing.expectEqual(@as(i32, 300), entry.frame.?.y);

    // root, left, right — root first, children after it.
    try testing.expectEqual(@as(usize, 3), entry.nodes.len);
    const root = entry.nodes[0].split.?;
    try testing.expectEqualStrings("vertical", root.layout);
    try testing.expectApproxEqAbs(@as(f32, 0.25), root.ratio, 0.0001);
    try testing.expectEqual(@as(u16, 1), root.left);
    try testing.expectEqual(@as(u16, 2), root.right);
    try testing.expect(entry.nodes[0].leaf == null);

    const left = entry.nodes[1].leaf.?;
    try testing.expectEqualStrings("aaaa", left.session_id.?);
    try testing.expectEqualStrings("left", left.title.?);
    try testing.expectEqualStrings("pane-a", left.pane_id.?);
    const right = entry.nodes[2].leaf.?;
    try testing.expectEqualStrings("bbbb", right.session_id.?);
    try testing.expectEqualStrings("logs", right.ipc_name.?);
    try testing.expect(right.title == null);
}

test "T2302: a Mac window's pane sidebar order comes across, a tab group's in tab order" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const first =
        \\{"id":"e1","tabGroupID":"g","tabIndex":0,"paneSidebarOrder":["B","A",7],
        \\"tree":{"leaf":{"_0":{"sessionID":"aaaa"}}}}
    ;
    const second =
        \\{"id":"e2","tabGroupID":"g","tabIndex":1,"paneSidebarOrder":["C"],
        \\"tree":{"leaf":{"_0":{"sessionID":"bbbb"}}}}
    ;
    const e1 = try translate(arena, first);
    // The non-string member is skipped, not fatal.
    try testing.expectEqual(@as(usize, 2), e1.pane_sidebar_order.len);
    const e2 = try translate(arena, second);
    const windows = try groupIntoWindows(arena, &.{ e2, e1 });
    try testing.expectEqual(@as(usize, 1), windows.len);
    const order = windows[0].pane_sidebar_order.?;
    try testing.expectEqual(@as(usize, 3), order.len);
    try testing.expectEqualStrings("B", order[0]);
    try testing.expectEqualStrings("A", order[1]);
    try testing.expectEqualStrings("C", order[2]);

    // A blob from before the field has none.
    const older = try translate(arena,
        \\{"id":"e","tree":{"leaf":{"_0":{"sessionID":"aaaa"}}}}
    );
    const lone = try groupIntoWindows(arena, &.{older});
    try testing.expect(lone[0].pane_sidebar_order == null);
}

test "T1847: a Mac window's pane sidebar pin and hidden flags come across" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const blob =
        \\{"id":"e","paneSidebarPinned":true,"paneSidebarHidden":false,
        \\"tree":{"leaf":{"_0":{"sessionID":"aaaa"}}}}
    ;
    const e = try translate(arena, blob);
    try testing.expectEqual(@as(?bool, true), e.pane_sidebar_pinned);
    try testing.expectEqual(@as(?bool, false), e.pane_sidebar_hidden);
    const windows = try groupIntoWindows(arena, &.{e});
    try testing.expectEqual(@as(?bool, true), windows[0].pane_sidebar_pinned);
    try testing.expectEqual(@as(?bool, false), windows[0].pane_sidebar_hidden);

    // A blob from before the fields, or one with a non-boolean, says nothing.
    const older =
        \\{"id":"e","tree":{"leaf":{"_0":{"sessionID":"aaaa"}}}}
    ;
    const garbled =
        \\{"id":"e","paneSidebarPinned":1,"paneSidebarHidden":"yes","tree":{"leaf":{"_0":{"sessionID":"aaaa"}}}}
    ;
    for ([_][]const u8{ older, garbled }) |text| {
        const old = try translate(arena, text);
        try testing.expectEqual(@as(?bool, null), old.pane_sidebar_pinned);
        try testing.expectEqual(@as(?bool, null), old.pane_sidebar_hidden);
    }
}

test "T3126: a Mac window's blades and focus history come across onto its tab" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const blob =
        \\{"id":"e","paneStack":{"rows":[{"leaves":[0,1,2],"start":2,"count":1,"shares":[1]}],
        \\"recency":[2,0]},"tree":{"leaf":{"_0":{"sessionID":"aaaa"}}}}
    ;
    const e = try translate(arena, blob);
    const ps = e.pane_stack.?;
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2 }, ps.rows[0].leaves);
    try testing.expectEqual(@as(u32, 2), ps.rows[0].start);
    try testing.expectEqualSlices(f64, &.{1.0}, ps.rows[0].shares.?);
    try testing.expectEqualSlices(u32, &.{ 2, 0 }, ps.recency);
    const windows = try groupIntoWindows(arena, &.{e});
    try testing.expectEqual(@as(u32, 1), windows[0].tabs[0].pane_stack.?.rows[0].count);
    try testing.expect(ps.rows[0].tucked == null);

    // Blades mid-row (T4578, Mac 9bc4487641 `Persisted.Row.tucked`).
    const mid = try translate(arena,
        \\{"id":"e","paneStack":{"rows":[{"leaves":[0,1,2,3],"start":0,"count":4,"tucked":[1,2]}],
        \\"recency":[0]},"tree":{"leaf":{"_0":{"sessionID":"aaaa"}}}}
    );
    try testing.expectEqualSlices(u32, &.{ 1, 2 }, mid.pane_stack.?.rows[0].tucked.?);

    // A blob from before the field, or a garbled one, keeps every row side
    // by side - and the window.
    for ([_][]const u8{
        \\{"id":"e","tree":{"leaf":{"_0":{"sessionID":"aaaa"}}}}
        ,
        \\{"id":"e","paneStack":"blades","tree":{"leaf":{"_0":{"sessionID":"aaaa"}}}}
        ,
        \\{"id":"e","paneStack":{"rows":[{"leaves":[-1],"start":0,"count":1}]},"tree":{"leaf":{"_0":{"sessionID":"aaaa"}}}}
        ,
    }) |text| try testing.expect((try translate(arena, text)).pane_stack == null);
}

test "T1832: a Mac window's deskVariant seed comes across, whatever its size" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // Above i64: std.json hands it over as a number string.
    const big =
        \\{"id":"e","deskVariant":{"seed":17293822569102704639},
        \\"tree":{"leaf":{"_0":{"sessionID":"aaaa"}}}}
    ;
    const e1 = try translate(arena, big);
    try testing.expectEqual(@as(?u64, 17293822569102704639), e1.desk_variant);
    const windows = try groupIntoWindows(arena, &.{e1});
    try testing.expectEqual(@as(?u64, 17293822569102704639), windows[0].desk_variant);

    const small =
        \\{"id":"e","deskVariant":{"seed":42},"tree":{"leaf":{"_0":{"sessionID":"aaaa"}}}}
    ;
    try testing.expectEqual(@as(?u64, 42), (try translate(arena, small)).desk_variant);

    // No variant, a zero, a negative or a malformed one: the default desk.
    for ([_][]const u8{
        \\{"id":"e","tree":{"leaf":{"_0":{"sessionID":"aaaa"}}}}
        ,
        \\{"id":"e","deskVariant":{"seed":0},"tree":{"leaf":{"_0":{"sessionID":"aaaa"}}}}
        ,
        \\{"id":"e","deskVariant":{"seed":-3},"tree":{"leaf":{"_0":{"sessionID":"aaaa"}}}}
        ,
        \\{"id":"e","deskVariant":"blue","tree":{"leaf":{"_0":{"sessionID":"aaaa"}}}}
        ,
    }) |blob| try testing.expectEqual(@as(?u64, null), (try translate(arena, blob)).desk_variant);
}

test "T337: a deeper tree keeps every child index above its parent" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // split( split(a, b), c ) — the left subtree is walked whole before `c`.
    const entry = try translate(arena,
        \\{"id":"e","tree":{"split":{"_0":{"direction":"horizontal","ratio":0.6,
        \\ "left":{"split":{"_0":{"direction":"vertical","ratio":0.5,
        \\   "left":{"leaf":{"_0":{"sessionID":"a"}}},
        \\   "right":{"leaf":{"_0":{"sessionID":"b"}}}}}},
        \\ "right":{"leaf":{"_0":{"sessionID":"c"}}}}}}}
    );

    try testing.expectEqual(@as(usize, 5), entry.nodes.len);
    const root = entry.nodes[0].split.?;
    try testing.expectEqual(@as(u16, 1), root.left);
    try testing.expectEqual(@as(u16, 4), root.right);
    const inner = entry.nodes[1].split.?;
    try testing.expectEqual(@as(u16, 2), inner.left);
    try testing.expectEqual(@as(u16, 3), inner.right);
    try testing.expectEqualStrings("a", entry.nodes[2].leaf.?.session_id.?);
    try testing.expectEqualStrings("b", entry.nodes[3].leaf.?.session_id.?);
    try testing.expectEqualStrings("c", entry.nodes[4].leaf.?.session_id.?);

    for (entry.nodes) |node| {
        const s = node.split orelse continue;
        try testing.expect(s.left > 0 and s.right > 0);
    }
}

test "T337: a single-leaf tree is one node, with or without the _0 wrapper" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const wrapped = try translate(arena,
        \\{"id":"e","tree":{"leaf":{"_0":{"sessionID":"solo"}}}}
    );
    try testing.expectEqual(@as(usize, 1), wrapped.nodes.len);
    try testing.expectEqualStrings("solo", wrapped.nodes[0].leaf.?.session_id.?);

    // The unwrapped spelling the E2E harness also accepts.
    const bare = try translate(arena,
        \\{"id":"e","tree":{"leaf":{"sessionID":"solo"}}}
    );
    try testing.expectEqual(@as(usize, 1), bare.nodes.len);
    try testing.expectEqualStrings("solo", bare.nodes[0].leaf.?.session_id.?);
}

test "T337: a viewer leaf keeps every field its restore re-opens from" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const entry = try translate(arena,
        \\{"id":"e","tree":{"leaf":{"_0":{"kind":"viewer",
        \\ "viewerLocation":"https://example.com/now",
        \\ "viewerHomeLocation":"https://example.com",
        \\ "viewerOriginDirectory":"/Users/x/repo","surfaceID":"pane-v"}}}}
    );
    const leaf = entry.nodes[0].leaf.?;
    try testing.expect(leaf.isViewer());
    try testing.expectEqualStrings("https://example.com/now", leaf.viewer_location.?);
    try testing.expectEqualStrings("https://example.com", leaf.viewer_home_location.?);
    try testing.expectEqualStrings("/Users/x/repo", leaf.viewer_origin_directory.?);
    try testing.expectEqualStrings("pane-v", leaf.pane_id.?);
    try testing.expect(leaf.session_id == null);
}

test "T752: a Mac leaf's working directory crosses as the remote-native path it is" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // The sessions this blob describes run on the MAC, so its POSIX path is
    // native to the agent a restore of these leaves opens against.
    const entry = try translate(arena,
        \\{"id":"e","tree":{"leaf":{"_0":{"sessionID":"s1",
        \\ "workingDirectory":"/Users/x/src/ghoztty"}}}}
    );
    try testing.expectEqualStrings(
        "/Users/x/src/ghoztty",
        entry.nodes[0].leaf.?.working_directory.?,
    );

    // Every blob written before the Mac seat records one: absent, which is the
    // agent's own default and exactly today's behavior.
    const older = try translate(arena,
        \\{"id":"e","tree":{"leaf":{"_0":{"sessionID":"s1"}}}}
    );
    try testing.expect(older.nodes[0].leaf.?.working_directory == null);
}

test "T337: the WP-D3 snapshot pair is dropped, and a banner is not" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // Mac's `layoutBlob` encodes the whole entry, snapshots included — unlike
    // win32's `serializeWindow`, which strips its own. Painting another viewer's
    // screen into this pane, and attaching at that viewer's stale offset, is the
    // failure T413 made unreachable on the win32 side; it must stay unreachable
    // when the blob came from a Mac.
    const entry = try translate(arena,
        \\{"id":"e","tree":{"leaf":{"_0":{"sessionID":"a","banner":"**build** ok",
        \\ "screenSnapshot":"SU5WSVNJQkxF","screenSnapshotOffset":9001}}}}
    );
    const leaf = entry.nodes[0].leaf.?;
    try testing.expect(leaf.screen_snapshot == null);
    try testing.expect(leaf.screen_snapshot_offset == null);
    try testing.expectEqualStrings("**build** ok", leaf.banner.?);
}

test "T1838: a Mac leaf's stashIndex is carried, and absent means on screen" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const entry = try translate(arena,
        \\{"id":"e","tree":{"split":{"_0":{"direction":"horizontal","ratio":0.5,
        \\ "left":{"leaf":{"_0":{"sessionID":"a"}}},
        \\ "right":{"leaf":{"_0":{"sessionID":"b","stashIndex":0}}}}}}}
    );
    try testing.expect(entry.nodes[1].leaf.?.stash_index == null);
    try testing.expectEqual(@as(?u32, 0), entry.nodes[2].leaf.?.stash_index);

    // A negative index is not a place in a stash.
    const bad = try translate(arena,
        \\{"id":"e","tree":{"leaf":{"_0":{"sessionID":"a","stashIndex":-1}}}}
    );
    try testing.expect(bad.nodes[0].leaf.?.stash_index == null);
}

test "T4306: a Mac leaf's paneTab is carried, absent and malformed mean no tab" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // The shape Mac's Codable `PaneTab` writes: `active` only when true.
    const entry = try translate(arena,
        \\{"id":"e","tree":{"split":{"_0":{"direction":"horizontal","ratio":0.5,
        \\ "left":{"leaf":{"_0":{"sessionID":"a","paneTab":{"group":0,"index":0,"active":true}}}},
        \\ "right":{"leaf":{"_0":{"sessionID":"b","paneTab":{"group":0,"index":1}}}}}}}}
    );
    try testing.expectEqual(session_layout.PaneTab{ .group = 0, .index = 0, .active = true }, entry.nodes[1].leaf.?.pane_tab.?);
    try testing.expectEqual(session_layout.PaneTab{ .group = 0, .index = 1, .active = null }, entry.nodes[2].leaf.?.pane_tab.?);

    const old = try translate(arena,
        \\{"id":"e","tree":{"leaf":{"_0":{"sessionID":"a"}}}}
    );
    try testing.expect(old.nodes[0].leaf.?.pane_tab == null);

    const bad = try translate(arena,
        \\{"id":"e","tree":{"leaf":{"_0":{"sessionID":"a","paneTab":{"group":-1,"index":0}}}}}
    );
    try testing.expect(bad.nodes[0].leaf.?.pane_tab == null);
}

test "T337: a malformed tree fails the entry rather than half-building it" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const cases = [_][]const u8{
        // A node that is neither leaf nor split.
        \\{"id":"e","tree":{"branch":{"_0":{}}}}
        ,
        // A split missing a child.
        \\{"id":"e","tree":{"split":{"_0":{"direction":"horizontal","ratio":0.5,
        \\ "left":{"leaf":{"_0":{}}}}}}}
        ,
        // A child that is not an object.
        \\{"id":"e","tree":{"split":{"_0":{"direction":"horizontal","ratio":0.5,
        \\ "left":7,"right":{"leaf":{"_0":{}}}}}}}
        ,
        // A leaf whose payload is a scalar still yields a (bare) leaf, but a
        // split whose payload is a scalar cannot be walked.
        \\{"id":"e","tree":{"split":{"_0":7}}}
        ,
    };
    for (cases) |bytes| {
        const v = try std.json.parseFromSliceLeaky(std.json.Value, arena, bytes, .{});
        try testing.expect(looksLikeEntry(v));
        try testing.expectError(error.MalformedTree, parseEntry(arena, v));
    }
}

test "T337: a pathologically deep tree is refused, not recursed" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var body: std.ArrayList(u8) = .empty;
    defer body.deinit(testing.allocator);
    const depth = max_depth + 8;
    try body.appendSlice(testing.allocator, "{\"id\":\"e\",\"tree\":");
    for (0..depth) |_| {
        try body.appendSlice(testing.allocator,
            \\{"split":{"_0":{"direction":"horizontal","ratio":0.5,"left":
        );
    }
    try body.appendSlice(testing.allocator,
        \\{"leaf":{"_0":{}}}
    );
    for (0..depth) |_| {
        try body.appendSlice(testing.allocator,
            \\,"right":{"leaf":{"_0":{}}}}}}
        );
    }
    try body.appendSlice(testing.allocator, "}");

    const v = try std.json.parseFromSliceLeaky(std.json.Value, arena, body.items, .{});
    try testing.expectError(error.TreeTooDeep, parseEntry(arena, v));
}

test "T337: bad scalars fall back instead of failing the window" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const entry = try translate(arena,
        \\{"tree":{"split":{"_0":{"direction":"sideways","ratio":9.5,
        \\ "left":{"leaf":{"_0":{"sessionID":""}}},
        \\ "right":{"leaf":{"_0":{"sessionID":"b"}}}}}},
        \\ "frame":{"x":0,"y":0,"width":0,"height":600},
        \\ "titleOverride":"","tabIndex":"nope"}
    );
    // An unknown direction is horizontal, an impossible ratio is an even split.
    try testing.expectEqualStrings("horizontal", entry.nodes[0].split.?.layout);
    try testing.expectApproxEqAbs(@as(f32, 0.5), entry.nodes[0].split.?.ratio, 0.0001);
    // A zero-extent frame is dropped rather than restored invisible.
    try testing.expect(entry.frame == null);
    // Empty strings are absent, not empty values.
    try testing.expect(entry.nodes[1].leaf.?.session_id == null);
    try testing.expect(entry.tab_title == null);
    try testing.expectEqual(@as(i64, 0), entry.tab_index);
    try testing.expectEqualStrings("", entry.id);
}

test "T337: tab siblings become one window in tabIndex order" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const gid = "GGGGGGGG-0000-4000-8000-000000000001";
    const second = try translate(arena,
        \\{"id":"e2","tabGroupID":"GGGGGGGG-0000-4000-8000-000000000001",
        \\ "tabIndex":1,"titleOverride":"second",
        \\ "tree":{"leaf":{"_0":{"sessionID":"bbbb"}}}}
    );
    const first = try translate(arena,
        \\{"id":"e1","tabGroupID":"GGGGGGGG-0000-4000-8000-000000000001",
        \\ "tabIndex":0,"titleOverride":"first","ipcName":"dev",
        \\ "windowTitleOverride":"pinned","windowTitleSetByUser":true,
        \\ "frame":{"x":10,"y":20,"width":800,"height":600},
        \\ "tree":{"leaf":{"_0":{"sessionID":"aaaa"}}}}
    );
    const standalone = try translate(arena,
        \\{"id":"e3","tree":{"leaf":{"_0":{"sessionID":"cccc"}}}}
    );
    try testing.expectEqualStrings(gid, first.tab_group_id.?);

    // Reply order puts the SECOND tab first; the group still sorts by tabIndex
    // and still takes the position its first-seen entry had.
    const windows = try groupIntoWindows(arena, &.{ second, first, standalone });
    try testing.expectEqual(@as(usize, 2), windows.len);

    const grouped = windows[0];
    try testing.expectEqualStrings("dev", grouped.id);
    try testing.expectEqualStrings("dev", grouped.ipc_name.?);
    try testing.expectEqualStrings("pinned", grouped.title_override.?);
    // T2404: Mac's by-user bit rides with the pin; an unpinned window has none.
    try testing.expectEqual(@as(?bool, true), grouped.title_set_by_user);
    try testing.expectEqual(@as(?bool, null), windows[1].title_set_by_user);
    try testing.expectEqual(@as(i32, 800), grouped.frame.?.w);
    // T1979: the points are declared as 96-dpi units so the restore scales
    // them; a window with no frame claims no scale.
    try testing.expectEqual(@as(?u32, 96), grouped.frame_dpi);
    try testing.expectEqual(@as(?u32, null), windows[1].frame_dpi);
    try testing.expectEqual(@as(usize, 2), grouped.tabs.len);
    try testing.expectEqualStrings("first", grouped.tabs[0].title.?);
    try testing.expectEqualStrings("second", grouped.tabs[1].title.?);
    try testing.expect(grouped.tabs[0].active);
    try testing.expect(!grouped.tabs[1].active);
    try testing.expectEqual(@as(u32, 0), grouped.active_tab);
    try testing.expectEqualStrings("aaaa", grouped.tabs[0].nodes[0].leaf.?.session_id.?);
    try testing.expectEqualStrings("bbbb", grouped.tabs[1].nodes[0].leaf.?.session_id.?);
    // Never adopt the Mac window's key — this copy must not overwrite it.
    try testing.expect(grouped.uuid == null);

    const alone = windows[1];
    try testing.expectEqualStrings("e3", alone.id);
    try testing.expectEqual(@as(usize, 1), alone.tabs.len);
}

test "T337: two standalone entries never merge, and an id-less one still names itself" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // No tabGroupID on either: they are separate windows, not one two-tab window.
    const a = try translate(arena,
        \\{"id":"e1","tree":{"leaf":{"_0":{"sessionID":"a"}}}}
    );
    const b = try translate(arena,
        \\{"tree":{"leaf":{"_0":{"sessionID":"b"}}}}
    );
    const windows = try groupIntoWindows(arena, &.{ a, b });
    try testing.expectEqual(@as(usize, 2), windows.len);
    try testing.expectEqualStrings("e1", windows[0].id);
    try testing.expectEqualStrings("mac-window-1", windows[1].id);
}

test "T623: a blob carrying primaryScreenHeight lands the right way up" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // A 1440x900 window whose bottom edge sits 300pt up a 1600pt-tall primary
    // display: its top is 1600 - (300 + 900) = 400 down from the screen top.
    const entry = try translate(arena,
        \\{"id":"e","primaryScreenHeight":1600,
        \\ "frame":{"x":120,"y":300,"width":1440,"height":900},
        \\ "tree":{"leaf":{"_0":{"sessionID":"a"}}}}
    );
    const f = entry.frame.?;
    try testing.expectEqual(@as(i32, 120), f.x); // x never converts
    try testing.expectEqual(@as(i32, 400), f.y);
    try testing.expectEqual(@as(i32, 1440), f.w);
    try testing.expectEqual(@as(i32, 900), f.h);

    // Fractional points (a Retina half-point origin) round rather than truncate.
    const frac = try translate(arena,
        \\{"id":"e","primaryScreenHeight":1117.5,
        \\ "frame":{"x":0,"y":100.25,"width":800,"height":600},
        \\ "tree":{"leaf":{"_0":{"sessionID":"a"}}}}
    );
    // 1117.5 - 100.25 - 600 = 417.25 → 417
    try testing.expectEqual(@as(i32, 417), frac.frame.?.y);
}

test "T623: a blob without the field keeps the verbatim pass-through" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // No field at all (every pre-T622 Mac blob), and every degenerate spelling
    // of one: none may invent a conversion.
    const cases = [_][]const u8{
        \\{"id":"e","frame":{"x":10,"y":250,"width":800,"height":600},
        \\ "tree":{"leaf":{"_0":{"sessionID":"a"}}}}
        ,
        \\{"id":"e","primaryScreenHeight":0,
        \\ "frame":{"x":10,"y":250,"width":800,"height":600},
        \\ "tree":{"leaf":{"_0":{"sessionID":"a"}}}}
        ,
        \\{"id":"e","primaryScreenHeight":-900,
        \\ "frame":{"x":10,"y":250,"width":800,"height":600},
        \\ "tree":{"leaf":{"_0":{"sessionID":"a"}}}}
        ,
        \\{"id":"e","primaryScreenHeight":"tall",
        \\ "frame":{"x":10,"y":250,"width":800,"height":600},
        \\ "tree":{"leaf":{"_0":{"sessionID":"a"}}}}
        ,
    };
    for (cases) |bytes| {
        const entry = try translate(arena, bytes);
        try testing.expectEqual(@as(i32, 250), entry.frame.?.y);
        try testing.expectEqual(@as(i32, 10), entry.frame.?.x);
    }
}

test "T623: a same-sized target screen never needs the reanchor rescue" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // Windows fully on a 2560x1440 source primary, converted for a 2560x1440
    // target: every one must land where `reanchor` leaves it alone. This is the
    // guarantee that the flip cannot trade "mirrored but visible" for
    // "correct but rescued to center".
    const screen: restore_frame.Rect = .{ .x = 0, .y = 0, .w = 2560, .h = 1440 };
    const frames = [_][4]i64{ // Cocoa {x, y, w, h}, all inside the source screen
        .{ 0, 0, 800, 600 }, // bottom-left corner
        .{ 1760, 840, 800, 600 }, // top-right corner
        .{ 400, 300, 1200, 900 }, // middle
        .{ 0, 0, 2560, 1440 }, // full screen
    };
    for (frames) |f| {
        const blob = try std.fmt.allocPrint(arena,
            \\{{"id":"e","primaryScreenHeight":1440,
            \\ "frame":{{"x":{d},"y":{d},"width":{d},"height":{d}}},
            \\ "tree":{{"leaf":{{"_0":{{"sessionID":"a"}}}}}}}}
        , .{ f[0], f[1], f[2], f[3] });
        const entry = try translate(arena, blob);
        const out = entry.frame.?;
        const rect: restore_frame.Rect = .{ .x = out.x, .y = out.y, .w = out.w, .h = out.h };
        try testing.expectEqual(rect, restore_frame.reanchor(rect, &.{screen}, screen));
        // And the flip really is a flip: the window's distance from the screen
        // top equals its Cocoa distance from the screen bottom's complement.
        try testing.expectEqual(@as(i32, @intCast(1440 - f[1] - f[3])), out.y);
    }
}

test "T337: grouping an empty set is an empty set" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const windows = try groupIntoWindows(arena, &.{});
    try testing.expectEqual(@as(usize, 0), windows.len);
}

test "T1979: a Mac window restores at its own size on a 200% display" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // A 1440x900-point window, read the way Restore All reads it, then
    // placed by the same pure rule `applyRestoreFrame` uses. At 200% the
    // points are two pixels each: 2880x1800, not the old half-size 1440x900.
    const entry = try translate(arena,
        \\{"id":"e","frame":{"x":120,"y":60,"width":1440,"height":900},
        \\ "tree":{"leaf":{"_0":{"sessionID":"a"}}}}
    );
    const windows = try groupIntoWindows(arena, &.{entry});
    const w = windows[0];
    const f = w.frame.?;
    const work: restore_frame.Rect = .{ .x = 0, .y = 0, .w = 3840, .h = 2088 };
    const rect: restore_frame.Rect = .{ .x = f.x, .y = f.y, .w = f.w, .h = f.h };

    const at200 = window_placement.fitToMonitor(rect, w.frame_dpi, 192, work);
    try testing.expectEqual(@as(i32, 2880), at200.w);
    try testing.expectEqual(@as(i32, 1800), at200.h);

    // At 100% a point IS a pixel, so nothing moves or resizes.
    try testing.expectEqual(rect, window_placement.fitToMonitor(rect, w.frame_dpi, 96, work));

    // At 150% the size scales by the same ratio as any other DPI change.
    const at150 = window_placement.fitToMonitor(rect, w.frame_dpi, 144, work);
    try testing.expectEqual(@as(i32, 2160), at150.w);
    try testing.expectEqual(@as(i32, 1350), at150.h);
}

test "T3137: a Mac entry's frontmost mark comes across to its window" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const blobs = [_][]const u8{
        "{\"id\":\"a\",\"tree\":{\"leaf\":{\"_0\":{\"sessionID\":\"aaaa\"}}}}",
        "{\"id\":\"b\",\"tabGroupID\":\"g\",\"tabIndex\":0,\"tree\":{\"leaf\":{\"_0\":{\"sessionID\":\"bbbb\"}}}}",
        "{\"id\":\"c\",\"tabGroupID\":\"g\",\"tabIndex\":1,\"frontmost\":true,\"tree\":{\"leaf\":{\"_0\":{\"sessionID\":\"cccc\"}}}}",
        "{\"id\":\"d\",\"frontmost\":false,\"tree\":{\"leaf\":{\"_0\":{\"sessionID\":\"dddd\"}}}}",
    };
    var entries: [blobs.len]Entry = undefined;
    for (blobs, &entries) |b, *e| e.* = try translate(arena, b);
    // Absent and false both read as "not in front" (Mac writes true or nothing).
    try testing.expectEqual(@as(?bool, null), entries[0].frontmost);
    try testing.expectEqual(@as(?bool, true), entries[2].frontmost);
    try testing.expectEqual(@as(?bool, null), entries[3].frontmost);

    const windows = try groupIntoWindows(arena, &entries);
    try testing.expectEqual(@as(usize, 3), windows.len);
    try testing.expectEqual(@as(?bool, null), windows[0].frontmost);
    // The group whose SECOND tab carried the mark is the front window.
    try testing.expectEqual(@as(?bool, true), windows[1].frontmost);
    try testing.expectEqual(@as(?bool, null), windows[2].frontmost);
}

test "T3176: a Mac leaf's tint and user-set title, and its entry's tab color, come across" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const entry = try translate(arena,
        \\{"id":"e","tabColor":4,"tree":{"split":{"_0":{"direction":"horizontal","ratio":0.5,
        \\ "left":{"leaf":{"_0":{"sessionID":"a","title":"build","titleSetByUser":true,"tint":"#1A2B3C"}}},
        \\ "right":{"leaf":{"_0":{"sessionID":"b","title":"zsh"}}}}}}}
    );
    const left = entry.nodes[1].leaf.?;
    try testing.expectEqual(@as(?bool, true), left.title_set_by_user);
    try testing.expectEqualStrings("#1A2B3C", left.tint.?);
    // Absent is the terminal's own title, untinted.
    const right = entry.nodes[2].leaf.?;
    try testing.expect(right.title_set_by_user == null);
    try testing.expect(right.tint == null);
    // TerminalTabColor raw value 4 is red, in both enums.
    try testing.expectEqualStrings("red", entry.tab_color.?);

    const windows = try groupIntoWindows(arena, &.{entry});
    try testing.expectEqualStrings("red", windows[0].tabs[0].color.?);

    // `none` (0), out of range, false, and a non-number all read as absent.
    const blobs = [_][]const u8{
        "{\"id\":\"n\",\"tabColor\":0,\"tree\":{\"leaf\":{\"_0\":{\"sessionID\":\"a\",\"titleSetByUser\":false}}}}",
        "{\"id\":\"o\",\"tabColor\":99,\"tree\":{\"leaf\":{\"_0\":{\"sessionID\":\"a\"}}}}",
        "{\"id\":\"s\",\"tabColor\":\"red\",\"tree\":{\"leaf\":{\"_0\":{\"sessionID\":\"a\",\"tint\":\"\"}}}}",
    };
    for (blobs) |b| {
        const e = try translate(arena, b);
        try testing.expect(e.tab_color == null);
        try testing.expect(e.nodes[0].leaf.?.title_set_by_user == null);
        try testing.expect(e.nodes[0].leaf.?.tint == null);
    }
}