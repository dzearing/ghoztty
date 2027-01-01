/// SurfaceMouse represents mouse helper functionality for the core surface.
///
/// It's currently small in scope; its purpose is to isolate mouse logic that
/// has gotten a bit complex (e.g. pointer shape handling for key events), but
/// the intention is to grow it later so that we can better test said logic).
const SurfaceMouse = @This();

const std = @import("std");
const builtin = @import("builtin");
const input = @import("input.zig");
const terminal = @import("terminal/main.zig");
const MouseShape = terminal.MouseShape;

/// For processing key events; the key that was physically pressed on the
/// keyboard.
physical_key: input.Key,

/// The mouse event tracking mode, if any.
mouse_event: terminal.MouseEvent,

/// The current terminal's mouse shape.
mouse_shape: MouseShape,

/// The last mods state when the last mouse button (whatever it was) was
/// pressed or release.
mods: input.Mods,

/// True if the mouse position is currently over a link.
over_link: bool,

/// True if the mouse pointer is currently hidden.
hidden: bool,

/// Translates key state to mouse shape (cursor) state, based on a state
/// machine.
///
/// There are 4 current states:
///
/// * text: starting state, displays a text bar.
/// * default: default state when in a mouse tracking mode. (e.g. vim, etc).
///   Displays an arrow pointer.
/// * pointer: default state when over a link. Displays a pointing finger.
/// * crosshair: any above state can transition to this when the rectangle
///   select keys are pressed (ctrl/super+alt).
///
/// Additionally, default can transition back to text if one of the shift keys
/// are pressed during mouse tracking mode.
///
/// Any secondary state transitions back to its default state when the
/// appropriate keys are released.
///
/// null is returned when the mouse shape does not need changing.
pub fn keyToMouseShape(self: SurfaceMouse) ?MouseShape {
    // Filter for appropriate key events
    if (!eligibleMouseShapeKeyEvent(self.physical_key)) return null;

    // Exceptions: link hover or hidden state overrides any other shape
    // processing and does not change state.
    //
    // TODO: As we unravel mouse state, we can fix this to be more explicit.
    if (self.over_link or self.hidden) {
        return null;
    }

    // Set our current default state
    var current_shape_state: MouseShape = undefined;
    if (self.mouse_event != .none) {
        // In mouse tracking mode, should be default (arrow pointer)
        current_shape_state = .default;
    } else {
        // Default terminal mode, should be text (text bar)
        current_shape_state = .text;
    }

    // Transition table.
    //
    // TODO: This could be updated eventually to be a true transition table if
    // we move to a full stateful mouse surface, e.g. very specific inputs
    // transitioning state based on previous state, versus flags like "is the
    // mouse over a link", etc.
    switch (current_shape_state) {
        .default => {
            if (isMouseModeOverrideState(self.mods) and isRectangleSelectState(self.mods)) {
                // Crosshair (rectangle select), only set if we are also
                // overriding (e.g. shift+ctrl+alt)
                return .crosshair;
            } else if (isMouseModeOverrideState(self.mods)) {
                // Normal override state
                return .text;
            } else {
                return .default;
            }
        },

        .text => {
            if (isRectangleSelectState(self.mods)) {
                // Crosshair (rectangle select)
                return .crosshair;
            } else {
                return .text;
            }
        },

        // Fall back on default state
        else => unreachable,
    }
}

fn eligibleMouseShapeKeyEvent(physical_key: input.Key) bool {
    return physical_key.ctrlOrSuper() or
        physical_key.leftOrRightShift() or
        physical_key.leftOrRightAlt();
}

fn isMouseModeOverrideState(mods: input.Mods) bool {
    return mods.shift;
}

/// Returns true if our modifiers put us in a state where dragging
/// should cause a rectangle select.
pub fn isRectangleSelectState(mods: input.Mods) bool {
    return if (comptime builtin.target.os.tag.isDarwin())
        mods.alt
    else
        mods.ctrlOrSuper() and mods.alt;
}

/// Preserve prompt boundaries, join TUI hard wraps, and cap both ends of a
/// soft-wrapped line (T3064). Hover validation and matching use exactly the
/// same limits, including the final row of a long line.
pub fn linkLine(screen: *const terminal.Screen, pin: terminal.Pin) ?terminal.Selection {
    return screen.selectLine(.{
        .pin = pin,
        .whitespace = null,
        .semantic_prompt_boundary = true,
        .hard_wraps = true,
        .max_rows = terminal.hard_wrap.max_extend,
    });
}

/// True when both pins name the identical cell of the active pages.
pub fn samePin(a: terminal.Pin, b: terminal.Pin) bool {
    return a.node == b.node and a.y == b.y and a.x == b.x;
}

/// What a mouse move should do about the link under the mouse.
pub const LinkHoverRefresh = enum {
    /// Match links at the new position.
    refresh,
    /// Still over the link already matched: keep it as is.
    keep,
    /// Nothing to do (not over a link, and the cell is unchanged).
    none,
};

/// Decides whether a mouse move re-matches links (T3064, PA-C10). A move
/// to a new cell, or a modifier change, re-matches. A move within the
/// same cell re-matches only when what sits under it changed (scroll,
/// screen switch, a reallocated page; a `keep` is then checked against the
/// live text by `HoverRun.unchanged`): until T3064 a mouse resting on a
/// link redid the whole match, two apprt actions and a full hover
/// rebuild for every pixel it moved.
pub const LinkHoverState = struct {
    over_link: bool,
    mods_changed: bool,
    last_point: ?terminal.point.Coordinate,
    point: terminal.point.Coordinate,
    last_pin: ?terminal.Pin,
    pin: ?terminal.Pin,
};

pub fn linkHoverRefresh(s: LinkHoverState) LinkHoverRefresh {
    if (s.mods_changed) return .refresh;
    const last_point = s.last_point orelse return .refresh;
    if (!last_point.eql(s.point)) return .refresh;
    if (s.last_pin) |a| {
        const b = s.pin orelse return .refresh;
        if (!samePin(a, b)) return .refresh;
    } else if (s.over_link or s.pin != null) return .refresh;
    return if (s.over_link) .keep else .none;
}

test "linkHoverRefresh: same cell keeps the link, anything else re-matches" {
    const testing = std.testing;
    const alloc = testing.allocator;
    var t: terminal.Terminal = try .init(alloc, .{ .cols = 10, .rows = 3 });
    defer t.deinit(alloc);
    const pages = &t.screens.active.pages;
    const p00 = pages.pin(.{ .viewport = .{ .x = 0, .y = 0 } }).?;
    const p10 = pages.pin(.{ .viewport = .{ .x = 1, .y = 0 } }).?;
    const pt: terminal.point.Coordinate = .{ .x = 0, .y = 0 };
    const base: LinkHoverState = .{
        .over_link = true,
        .mods_changed = false,
        .last_point = pt,
        .point = pt,
        .last_pin = p00,
        .pin = p00,
    };

    // Pixel moves inside the hovered link's cell do no work.
    try testing.expectEqual(LinkHoverRefresh.keep, linkHoverRefresh(base));

    // Not over a link and still in the same cell: nothing to redo.
    var s = base;
    s.over_link = false;
    try testing.expectEqual(LinkHoverRefresh.none, linkHoverRefresh(s));

    // A new cell, a first move, or a modifier change re-matches.
    s = base;
    s.point = .{ .x = 1, .y = 0 };
    try testing.expectEqual(LinkHoverRefresh.refresh, linkHoverRefresh(s));
    s = base;
    s.last_point = null;
    try testing.expectEqual(LinkHoverRefresh.refresh, linkHoverRefresh(s));
    s = base;
    s.mods_changed = true;
    try testing.expectEqual(LinkHoverRefresh.refresh, linkHoverRefresh(s));
    s = base;
    s.over_link = false;
    s.mods_changed = true;
    try testing.expectEqual(LinkHoverRefresh.refresh, linkHoverRefresh(s));

    // Same viewport cell but different content under it (scrolled): re-match.
    s = base;
    s.pin = p10;
    try testing.expectEqual(LinkHoverRefresh.refresh, linkHoverRefresh(s));
    s.over_link = false; // a negative cache entry can scroll away too
    try testing.expectEqual(LinkHoverRefresh.refresh, linkHoverRefresh(s));
    s = base;
    s.last_pin = null;
    try testing.expectEqual(LinkHoverRefresh.refresh, linkHoverRefresh(s));
}

/// The live text a hover was matched against. Two questions are asked of it,
/// and both compare live cells, not dirty flags consumed by the renderer or
/// page addresses alone:
///
/// * `unchanged`: is the line under a resting pointer still the one the
///   preview came from? A TUI rewrites a printed URL in the same cells, so
///   the pin alone cannot say (T4687). Valid for any line.
/// * `covers`: may another column reuse the match? Moving across a long,
///   unchanged match (or a line with no matches) need not format the whole
///   logical line, rerun Oniguruma or announce the same preview at every
///   column. Only for plain soft-wrapped lines (`span`).
///
/// Only a hover can use this; a press always matches afresh.
pub const HoverRun = struct {
    cells: std.ArrayList(u8) = .empty,
    row: ?terminal.Pin = null,
    row_offset: usize = 0,
    start_x: usize = 0,
    end_x: usize = 0,
    cols: usize = 0,
    first: usize = 0,
    last: usize = 0,
    hit: bool = false,
    span: bool = false,

    /// `linkLine` bounds a line to 65 rows, so this is about 1,000 columns.
    /// A line past it is never "unchanged" and is matched again instead.
    const max_bytes = 512 * 1024;

    /// `span` is false when the match cannot speak for other columns.
    pub fn remember(
        self: *HoverRun,
        alloc: std.mem.Allocator,
        line: terminal.Selection,
        pin: terminal.Pin,
        matched: ?terminal.Selection,
        span: bool,
    ) void {
        self.row = null;
        const cols = pin.node.data.size.cols;
        self.start_x = line.start().x;
        self.end_x = line.end().x;
        // Spacer cells do not correspond one-to-one to mapped columns.
        self.span = span and !sameRow(line.start(), line.end()) and
            for (pin.node.data.getCells(pin.rowAndCell().row)) |cell| {
                if (cell.wide != .narrow) break false;
            } else true;
        self.cells.clearRetainingCapacity();
        var it = line.start().rowIterator(.right_down, line.end());
        while (it.next()) |p| {
            const row = p.rowAndCell().row;
            // Reflow seams and out-of-line content can't be mapped by column.
            if (row.grapheme or row.hyperlink or (!row.wrap and !sameRow(p, line.end()))) self.span = false;
            if (sameRow(pin, p)) self.row_offset = self.cells.items.len;
            const cells = p.node.data.getCells(row);
            if (cells.len != cols or self.cells.items.len + cells.len * @sizeOf(terminal.Cell) > max_bytes) return;
            self.cells.appendSlice(alloc, std.mem.sliceAsBytes(cells)) catch return;
            if (row.grapheme) for (cells) |*cell| if (cell.hasGrapheme()) {
                const cps = p.node.data.lookupGrapheme(cell) orelse continue;
                self.cells.appendSlice(alloc, std.mem.sliceAsBytes(cps)) catch return;
            };
        }
        self.first = 0;
        self.last = cols - 1;
        if (matched) |sel| {
            if (sameRow(sel.start(), pin)) self.first = sel.start().x;
            if (sameRow(sel.end(), pin)) self.last = sel.end().x;
        }
        self.cols = cols;
        self.hit = matched != null;
        self.row = pin;
    }

    pub fn covers(self: *const HoverRun, screen: *const terminal.Screen, pin: terminal.Pin, hit: bool) bool {
        if (!self.span or self.hit != hit or pin.x < self.first or pin.x > self.last) return false;
        return self.unchanged(screen, pin);
    }

    /// False when unknown, so a hover that could not be recorded re-matches.
    pub fn unchanged(self: *const HoverRun, screen: *const terminal.Screen, pin: terminal.Pin) bool {
        const prev = self.row orelse return false;
        if (!sameRow(prev, pin)) return false;
        const line = linkLine(screen, pin) orelse return false;
        if (line.start().x != self.start_x or line.end().x != self.end_x) return false;
        var bytes = self.cells.items;
        var it = line.start().rowIterator(.right_down, line.end());
        while (it.next()) |p| {
            if (sameRow(pin, p) and self.cells.items.len - bytes.len != self.row_offset) return false;
            const row = p.rowAndCell().row;
            const cells = p.node.data.getCells(row);
            if (cells.len != self.cols) return false;
            if (!take(&bytes, std.mem.sliceAsBytes(cells))) return false;
            if (row.grapheme) for (cells) |*cell| if (cell.hasGrapheme()) {
                const cps = p.node.data.lookupGrapheme(cell) orelse continue;
                if (!take(&bytes, std.mem.sliceAsBytes(cps))) return false;
            };
        }
        return bytes.len == 0;
    }

    fn take(bytes: *[]u8, current: []const u8) bool {
        if (!std.mem.startsWith(u8, bytes.*, current)) return false;
        bytes.* = bytes.*[current.len..];
        return true;
    }

    fn sameRow(a: terminal.Pin, b: terminal.Pin) bool {
        return a.node == b.node and a.y == b.y;
    }
};

test "long-line hover reuses only the same span over unchanged live cells" {
    const testing = std.testing;
    var screen = try terminal.Screen.init(testing.allocator, .{ .cols = 5, .rows = 4, .max_scrollback = 0 });
    defer screen.deinit();
    try screen.testWriteString("abcdefghijk");
    const a = screen.pages.pin(.{ .active = .{ .x = 1, .y = 1 } }).?;
    var b = a;
    b.x = 2;
    var run: HoverRun = .{};
    defer run.cells.deinit(testing.allocator);
    const line = linkLine(&screen, a).?;
    run.remember(testing.allocator, line, a, terminal.Selection.init(a, b, false), true);
    try testing.expect(run.covers(&screen, b, true));
    b.x = 3;
    try testing.expect(!run.covers(&screen, b, true));
    run.remember(testing.allocator, line, a, null, true);
    try testing.expect(run.covers(&screen, b, false));
    line.start().rowAndCell().cell.content.codepoint = 'X';
    try testing.expect(!run.covers(&screen, b, false));
}

test "a printed URL rewritten in the same cells is not the hovered one any more" {
    const testing = std.testing;
    // `same_row`: overwrite from column 0, as a TUI redraw does, or append.
    const cases = [_]struct { before: []const u8, after: []const u8, same_row: bool = true }{
        // One short row: never reused across columns, always checked.
        .{ .before = "http://h/a", .after = "http://h/b" },
        // Only the text after the old match changed: the match may grow.
        .{ .before = "http://h/a", .after = "/more", .same_row = false },
        // Same base letter, different combining mark.
        .{ .before = "http://h/e\u{301}", .after = "http://h/e\u{300}" },
        // A wide character on the row.
        .{ .before = "http://h/a \u{6f22}", .after = "http://h/b" },
    };
    for (cases) |case| {
        var t: terminal.Terminal = try .init(testing.allocator, .{ .cols = 20, .rows = 4 });
        defer t.deinit(testing.allocator);
        try t.printString(case.before);
        const screen = t.screens.active;
        const pin = screen.pages.pin(.{ .active = .{ .x = 3, .y = 0 } }).?;
        var run: HoverRun = .{};
        defer run.cells.deinit(testing.allocator);
        try testing.expect(!run.unchanged(screen, pin));
        const line = linkLine(screen, pin).?;
        run.remember(testing.allocator, line, pin, line, true);
        try testing.expect(run.unchanged(screen, pin));
        try testing.expect(!run.covers(screen, pin, true));
        if (case.same_row) {
            // A redraw of the same text is not a change.
            t.carriageReturn();
            try t.printString(case.before);
            try testing.expect(run.unchanged(screen, pin));
            t.carriageReturn();
        }
        try t.printString(case.after);
        try testing.expect(!run.unchanged(screen, pin));
    }
}

/// An owned link press also owns motion and release, even when cancelled:
/// the TUI never saw a button-down and must not see half a gesture.
pub const LinkPress = struct {
    cell: terminal.point.Coordinate,
    target: [:0]const u8,
    ctrl: bool,
    cancelled: bool = false,

    pub fn move(self: *LinkPress, cell: terminal.point.Coordinate) void {
        if (!self.cell.eql(cell)) self.cancelled = true;
    }

    pub fn matches(self: LinkPress, cell: terminal.point.Coordinate, target: []const u8) bool {
        return !self.cancelled and self.cell.eql(cell) and std.mem.eql(u8, self.target, target);
    }
};

/// A redraw can replace an OSC 8 destination without moving its cell.
/// Check only that cell, without allocating or re-running a line match.
pub fn uriChanged(old: ?[]const u8, current: ?[]const u8) bool {
    const before = old orelse return current != null;
    return !std.mem.eql(u8, before, current orelse return true);
}

test "in-place OSC 8 replacement invalidates the hover even if the label stayed put" {
    const expect = std.testing.expect;
    try expect(!uriChanged(null, null));
    try expect(!uriChanged("https://a", "https://a"));
    try expect(uriChanged("https://a", "https://b"));
    try expect(uriChanged("https://a", null));
    try expect(uriChanged(null, "https://b"));
}

test "link presses bind the target and cancel permanently on a drag" {
    const expect = std.testing.expect;
    const cell: terminal.point.Coordinate = .{ .x = 3, .y = 1 };
    var press: LinkPress = .{ .cell = cell, .target = "http://localhost/a", .ctrl = false };
    try expect(press.matches(cell, "http://localhost/a"));
    try expect(!press.matches(cell, "http://localhost/b"));
    press.move(.{ .x = 4, .y = 1 });
    press.move(cell);
    try expect(!press.matches(cell, "http://localhost/a"));
}

test "keyToMouseShape" {
    const testing = std.testing;

    {
        // No specific key pressed
        const m: SurfaceMouse = .{
            .physical_key = .unidentified,
            .mouse_event = .none,
            .mouse_shape = .progress,
            .mods = .{},
            .over_link = false,
            .hidden = false,
        };

        const got = m.keyToMouseShape();
        try testing.expect(got == null);
    }

    {
        // Over a link. NOTE: This tests that we don't touch the inbound state,
        // not necessarily if we're over a link.
        const m: SurfaceMouse = .{
            .physical_key = .shift_left,
            .mouse_event = .none,
            .mouse_shape = .progress,
            .mods = .{},
            .over_link = true,
            .hidden = false,
        };

        const got = m.keyToMouseShape();
        try testing.expect(got == null);
    }

    {
        // Mouse is currently hidden
        const m: SurfaceMouse = .{
            .physical_key = .shift_left,
            .mouse_event = .none,
            .mouse_shape = .progress,
            .mods = .{},
            .over_link = true,
            .hidden = true,
        };

        const got = m.keyToMouseShape();
        try testing.expect(got == null);
    }

    {
        // default, no mods (mouse tracking)
        const m: SurfaceMouse = .{
            .physical_key = .shift_left,
            .mouse_event = .x10,
            .mouse_shape = .default,
            .mods = .{},
            .over_link = false,
            .hidden = false,
        };

        const want: MouseShape = .default;
        const got = m.keyToMouseShape();
        try testing.expect(want == got);
    }

    {
        // default -> crosshair (mouse tracking)
        const m: SurfaceMouse = .{
            .physical_key = .alt_left,
            .mouse_event = .x10,
            .mouse_shape = .default,
            .mods = .{ .ctrl = true, .super = true, .alt = true, .shift = true },
            .over_link = false,
            .hidden = false,
        };

        const want: MouseShape = .crosshair;
        const got = m.keyToMouseShape();
        try testing.expect(want == got);
    }

    {
        // default -> text (mouse tracking)
        const m: SurfaceMouse = .{
            .physical_key = .shift_left,
            .mouse_event = .x10,
            .mouse_shape = .default,
            .mods = .{ .shift = true },
            .over_link = false,
            .hidden = false,
        };

        const want: MouseShape = .text;
        const got = m.keyToMouseShape();
        try testing.expect(want == got);
    }

    {
        // crosshair -> text (mouse tracking)
        const m: SurfaceMouse = .{
            .physical_key = .alt_left,
            .mouse_event = .x10,
            .mouse_shape = .crosshair,
            .mods = .{ .shift = true },
            .over_link = false,
            .hidden = false,
        };

        const want: MouseShape = .text;
        const got = m.keyToMouseShape();
        try testing.expect(want == got);
    }

    {
        // crosshair -> default (mouse tracking)
        const m: SurfaceMouse = .{
            .physical_key = .alt_left,
            .mouse_event = .x10,
            .mouse_shape = .crosshair,
            .mods = .{},
            .over_link = false,
            .hidden = false,
        };

        const want: MouseShape = .default;
        const got = m.keyToMouseShape();
        try testing.expect(want == got);
    }

    {
        // text -> crosshair (mouse tracking)
        const m: SurfaceMouse = .{
            .physical_key = .alt_left,
            .mouse_event = .x10,
            .mouse_shape = .text,
            .mods = .{ .ctrl = true, .super = true, .alt = true, .shift = true },
            .over_link = false,
            .hidden = false,
        };

        const want: MouseShape = .crosshair;
        const got = m.keyToMouseShape();
        try testing.expect(want == got);
    }

    {
        // text -> default (mouse tracking)
        const m: SurfaceMouse = .{
            .physical_key = .shift_left,
            .mouse_event = .x10,
            .mouse_shape = .text,
            .mods = .{},
            .over_link = false,
            .hidden = false,
        };

        const want: MouseShape = .default;
        const got = m.keyToMouseShape();
        try testing.expect(want == got);
    }

    {
        // text, no mods (no mouse tracking)
        const m: SurfaceMouse = .{
            .physical_key = .shift_left,
            .mouse_event = .none,
            .mouse_shape = .text,
            .mods = .{},
            .over_link = false,
            .hidden = false,
        };

        const want: MouseShape = .text;
        const got = m.keyToMouseShape();
        try testing.expect(want == got);
    }

    {
        // text -> crosshair (no mouse tracking)
        const m: SurfaceMouse = .{
            .physical_key = .alt_left,
            .mouse_event = .none,
            .mouse_shape = .text,
            .mods = .{ .ctrl = true, .super = true, .alt = true },
            .over_link = false,
            .hidden = false,
        };

        const want: MouseShape = .crosshair;
        const got = m.keyToMouseShape();
        try testing.expect(want == got);
    }

    {
        // crosshair -> text (no mouse tracking)
        const m: SurfaceMouse = .{
            .physical_key = .alt_left,
            .mouse_event = .none,
            .mouse_shape = .crosshair,
            .mods = .{},
            .over_link = false,
            .hidden = false,
        };

        const want: MouseShape = .text;
        const got = m.keyToMouseShape();
        try testing.expect(want == got);
    }
}
