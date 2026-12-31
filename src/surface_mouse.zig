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

/// Moving across a long, unchanged match (or a line with no matches) need
/// not format the whole logical line, rerun Oniguruma or announce the same
/// preview at every column. Only a hover can use this. Compare live cells,
/// not dirty flags consumed by the renderer or page addresses alone.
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

    pub fn remember(self: *HoverRun, alloc: std.mem.Allocator, line: terminal.Selection, pin: terminal.Pin, matched: ?terminal.Selection) void {
        self.row = null;
        const cols = pin.node.data.size.cols;
        if (sameRow(line.start(), line.end())) return;
        // Spacer cells do not correspond one-to-one to mapped columns.
        for (pin.node.data.getCells(pin.rowAndCell().row)) |cell| {
            if (cell.wide != .narrow) return;
        }
        self.start_x = line.start().x;
        self.end_x = line.end().x;
        self.cells.clearRetainingCapacity();
        var it = line.start().rowIterator(.right_down, line.end());
        while (it.next()) |p| {
            const bytes = rowBytes(p, line.end(), cols) orelse return;
            if (sameRow(pin, p)) self.row_offset = self.cells.items.len;
            if (self.cells.items.len + bytes.len > 128 * 1024) return;
            self.cells.appendSlice(alloc, bytes) catch return;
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
        const prev = self.row orelse return false;
        if (!sameRow(prev, pin) or self.hit != hit or pin.x < self.first or pin.x > self.last) return false;
        const line = linkLine(screen, pin) orelse return false;
        if (line.start().x != self.start_x or line.end().x != self.end_x) return false;
        var bytes = self.cells.items;
        var it = line.start().rowIterator(.right_down, line.end());
        while (it.next()) |p| {
            const current = rowBytes(p, line.end(), self.cols) orelse return false;
            if (sameRow(pin, p) and self.cells.items.len - bytes.len != self.row_offset) return false;
            if (!std.mem.startsWith(u8, bytes, current)) return false;
            bytes = bytes[current.len..];
        }
        return bytes.len == 0;
    }

    fn rowBytes(p: terminal.Pin, end: terminal.Pin, cols: usize) ?[]const u8 {
        const row = p.rowAndCell().row;
        // Reflow seams and out-of-line content can't be compared by cells.
        if (row.grapheme or row.hyperlink or (!row.wrap and !sameRow(p, end))) return null;
        const cells = p.node.data.getCells(row);
        if (cells.len != cols) return null;
        return std.mem.sliceAsBytes(cells);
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
    run.remember(testing.allocator, line, a, terminal.Selection.init(a, b, false));
    try testing.expect(run.covers(&screen, b, true));
    b.x = 3;
    try testing.expect(!run.covers(&screen, b, true));
    run.remember(testing.allocator, line, a, null);
    try testing.expect(run.covers(&screen, b, false));
    line.start().rowAndCell().cell.content.codepoint = 'X';
    try testing.expect(!run.covers(&screen, b, false));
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
