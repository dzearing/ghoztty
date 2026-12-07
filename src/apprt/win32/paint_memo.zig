//! One value built once per paint and lent to every reader inside it (T2994).
//!
//! The stacked-panes grid is the one layout function every geometry walk
//! reads, and one elevated chrome paint used to lay it out four or five
//! times over: the gutters, the desk's slots, the tucked strips, the lit
//! gutter bar and the strips again - each walk a heap build plus a full
//! layout, and growing with the pane count. Nothing a paint does changes the
//! tree, so the grid it reads is the same every time.
//!
//! `PaintMemo(T)` is that sharing, kept pure so the lane can test it: a paint
//! opens a scope (`begin`/`end`, nestable - the GetDC pass and the window's
//! own paint can each open one), the first `get` inside it builds, every
//! later `get` lends the same value, and `end` of the outermost scope frees
//! it. Outside a scope `get` builds fresh, exactly as before.
//!
//! `bypass` is the staleness valve: whatever changes the layout mid-scope
//! calls it, and every later `get` in that scope builds fresh again. The
//! memo's value is NOT freed there - a reader further up the stack may still
//! hold the lent copy - only at the outermost `end`.
const std = @import("std");

pub fn PaintMemo(comptime T: type) type {
    return struct {
        const Self = @This();

        /// Open scopes; the value lives while this is non-zero.
        depth: u32 = 0,
        /// Built this scope (a null build is remembered too: a hero or
        /// zoomed tab has no grid, and asking again would not give it one).
        built: bool = false,
        value: ?T = null,
        /// Set by `bypass`: later `get`s in this scope build fresh.
        stale: bool = false,
        /// Builds this memo ran, for the test and the trace.
        builds: u32 = 0,

        pub fn begin(self: *Self) void {
            self.depth += 1;
        }

        /// Close a scope; the outermost one frees the value with `free`.
        pub fn end(self: *Self, ctx: anytype, comptime free: fn (@TypeOf(ctx), *T) void) void {
            std.debug.assert(self.depth > 0);
            self.depth -= 1;
            if (self.depth != 0) return;
            if (self.value) |*v| free(ctx, v);
            self.value = null;
            self.built = false;
            self.stale = false;
        }

        /// Whatever changed under a scope's value: no later `get` in this
        /// scope lends it.
        pub fn bypass(self: *Self) void {
            if (self.depth > 0) self.stale = true;
        }

        /// Whether a `get` now would lend rather than build.
        pub fn lending(self: *const Self) bool {
            return self.depth > 0 and !self.stale;
        }

        /// The value: lent from the scope (`lent` is true - do not free it),
        /// or built fresh outside one or after a `bypass` (`lent` is false -
        /// the caller owns it, as it always did).
        pub fn get(self: *Self, ctx: anytype, comptime build: fn (@TypeOf(ctx)) ?T) Got {
            if (!self.lending()) {
                self.builds += 1;
                return .{ .value = build(ctx), .lent = false };
            }
            if (!self.built) {
                self.builds += 1;
                self.value = build(ctx);
                self.built = true;
            }
            return .{ .value = self.value, .lent = true };
        }

        pub const Got = struct { value: ?T, lent: bool };
    };
}

const testing = std.testing;

const Probe = struct {
    made: u32 = 0,
    freed: u32 = 0,
    none: bool = false,

    fn build(p: *Probe) ?u32 {
        if (p.none) return null;
        p.made += 1;
        return p.made;
    }

    fn free(p: *Probe, v: *u32) void {
        _ = v;
        p.freed += 1;
    }
};

test "outside a scope every get builds and the caller owns it" {
    var p: Probe = .{};
    var m: PaintMemo(u32) = .{};
    const a = m.get(&p, Probe.build);
    const b = m.get(&p, Probe.build);
    try testing.expect(!a.lent and !b.lent);
    try testing.expectEqual(@as(?u32, 1), a.value);
    try testing.expectEqual(@as(?u32, 2), b.value);
    try testing.expectEqual(@as(u32, 2), m.builds);
}

test "one paint builds once, however many readers it has" {
    var p: Probe = .{};
    var m: PaintMemo(u32) = .{};
    m.begin();
    // The five readers of one elevated paint.
    for (0..5) |_| {
        const g = m.get(&p, Probe.build);
        try testing.expect(g.lent);
        try testing.expectEqual(@as(?u32, 1), g.value);
    }
    try testing.expectEqual(@as(u32, 1), m.builds);
    try testing.expectEqual(@as(u32, 0), p.freed);
    m.end(&p, Probe.free);
    try testing.expectEqual(@as(u32, 1), p.freed);
    // The next paint builds its own.
    m.begin();
    try testing.expectEqual(@as(?u32, 2), m.get(&p, Probe.build).value);
    m.end(&p, Probe.free);
    try testing.expectEqual(@as(u32, 2), p.freed);
}

test "a nested scope shares the outer one's value and does not free it" {
    var p: Probe = .{};
    var m: PaintMemo(u32) = .{};
    m.begin();
    _ = m.get(&p, Probe.build);
    m.begin();
    try testing.expectEqual(@as(?u32, 1), m.get(&p, Probe.build).value);
    m.end(&p, Probe.free);
    try testing.expectEqual(@as(u32, 0), p.freed);
    try testing.expectEqual(@as(?u32, 1), m.get(&p, Probe.build).value);
    m.end(&p, Probe.free);
    try testing.expectEqual(@as(u32, 1), p.freed);
    try testing.expectEqual(@as(u32, 1), m.builds);
}

test "a bypass builds fresh for the rest of the scope and keeps the lent value alive" {
    var p: Probe = .{};
    var m: PaintMemo(u32) = .{};
    m.begin();
    const before = m.get(&p, Probe.build);
    m.bypass();
    const after = m.get(&p, Probe.build);
    try testing.expect(!after.lent);
    try testing.expectEqual(@as(?u32, 2), after.value);
    // The reader holding `before` still has a live value.
    try testing.expectEqual(@as(u32, 0), p.freed);
    try testing.expectEqual(@as(?u32, 1), before.value);
    m.end(&p, Probe.free);
    try testing.expectEqual(@as(u32, 1), p.freed);
    // Stale does not leak into the next paint.
    m.begin();
    try testing.expect(m.get(&p, Probe.build).lent);
    m.end(&p, Probe.free);
}

test "a bypass outside a scope is nothing" {
    var m: PaintMemo(u32) = .{};
    m.bypass();
    m.begin();
    try testing.expect(m.lending());
    var p: Probe = .{};
    m.end(&p, Probe.free);
}

test "a null build is remembered for the scope and frees nothing" {
    var p: Probe = .{ .none = true };
    var m: PaintMemo(u32) = .{};
    m.begin();
    try testing.expectEqual(@as(?u32, null), m.get(&p, Probe.build).value);
    try testing.expectEqual(@as(?u32, null), m.get(&p, Probe.build).value);
    try testing.expectEqual(@as(u32, 1), m.builds);
    m.end(&p, Probe.free);
    try testing.expectEqual(@as(u32, 0), p.freed);
}
