const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const oni = @import("oniguruma");
const inputpkg = @import("../input.zig");
const terminal = @import("../terminal/main.zig");
const point = terminal.point;
const Screen = terminal.Screen;
const Terminal = terminal.Terminal;

const log = std.log.scoped(.renderer_link);

/// The link configuration needed for renderers.
pub const Link = struct {
    /// The regular expression to match the link against.
    regex: oni.Regex,

    /// The situations in which the link should be highlighted.
    highlight: inputpkg.Link.Highlight,

    pub fn deinit(self: *Link) void {
        self.regex.deinit();
    }
};

/// A set of links. This provides a higher level API for renderers
/// to match against a viewport and determine if cells are part of
/// a link.
pub const Set = struct {
    links: []Link,

    /// Returns the slice of links from the configuration.
    pub fn fromConfig(
        alloc: Allocator,
        config: []const inputpkg.Link,
    ) !Set {
        var links: std.ArrayList(Link) = .empty;
        defer links.deinit(alloc);

        for (config) |link| {
            var regex = try link.oniRegex();
            errdefer regex.deinit();
            try links.append(alloc, .{
                .regex = regex,
                .highlight = link.highlight,
            });
        }

        return .{ .links = try links.toOwnedSlice(alloc) };
    }

    pub fn deinit(self: *Set, alloc: Allocator) void {
        for (self.links) |*link| link.deinit();
        alloc.free(self.links);
    }

    /// True when at least one link's highlight conditions can be met for
    /// this mouse state, i.e. when `renderCellMap` could produce a match.
    /// With the default links (hover + Ctrl/Cmd) this is false on every
    /// frame where the modifier is not held, so the caller (and
    /// `renderCellMap` itself) can skip building the viewport string and
    /// its per-byte coordinate map entirely (T2971).
    pub fn canHighlight(
        self: *const Set,
        mouse_viewport: ?point.Coordinate,
        mouse_mods: inputpkg.Mods,
    ) bool {
        for (self.links) |link| switch (link.highlight) {
            .always => return true,
            .always_mods => |v| if (mouse_mods.equal(v)) return true,
            .hover => if (mouse_viewport != null) return true,
            .hover_mods => |v| if (mouse_viewport != null and mouse_mods.equal(v)) return true,
        };
        return false;
    }

    /// Fills matches with the matches from regex link matches.
    ///
    /// `seams`, if set, are the TUI hard wraps of the render state's rows
    /// (see `terminal.RenderState.StringOptions.seams`), so a URL a TUI
    /// broke across rows highlights as one link — the same link a click
    /// on it opens.
    ///
    /// This is `collect` + `apply` with a throwaway cache. A renderer
    /// that draws many frames over the same screen text keeps a
    /// `Matches` instead, so the regexes run once per text change rather
    /// than once per frame (T3100).
    pub fn renderCellMap(
        self: *const Set,
        alloc: Allocator,
        result: *terminal.RenderState.CellSet,
        render_state: *const terminal.RenderState,
        seams: ?[]const ?terminal.hard_wrap.Seam,
        mouse_viewport: ?point.Coordinate,
        mouse_mods: inputpkg.Mods,
    ) !void {
        // Fast path: no link can highlight this frame (no links at all, or
        // the default hover+mods links with the modifier not held). The
        // viewport string and byte map below cost cols x rows of
        // allocation per frame, so never build them for nothing (T2971).
        if (!self.canHighlight(mouse_viewport, mouse_mods)) return;

        var matches: Matches = .empty;
        defer matches.deinit(alloc);
        try self.collect(alloc, alloc, &matches, render_state, seams);
        try self.apply(alloc, &matches, result, mouse_viewport, mouse_mods);
    }

    /// Runs every link's regex over the render state's text and stores
    /// each match as a run of viewport cells in `matches`, whatever the
    /// mouse and modifiers are. The result stays true for as long as the
    /// screen text does, so the caller re-collects only when the render
    /// state reports a change (or the link set itself changed).
    ///
    /// `alloc` owns `matches`' storage; `scratch` holds the viewport
    /// string and its byte map, which are freed before this returns.
    pub fn collect(
        self: *const Set,
        alloc: Allocator,
        scratch: Allocator,
        matches: *Matches,
        render_state: *const terminal.RenderState,
        seams: ?[]const ?terminal.hard_wrap.Seam,
    ) !void {
        matches.clear();
        errdefer matches.clear();

        // Convert our render state to a string + byte map.
        var builder: std.Io.Writer.Allocating = .init(scratch);
        defer builder.deinit();
        var map: terminal.RenderState.StringMap = .empty;
        defer map.deinit(scratch);
        try render_state.string(&builder.writer, .{
            .map = .{ .alloc = scratch, .map = &map },
            .seams = seams,
        });

        const str = builder.writer.buffered();

        // Go through each link and record every match.
        for (self.links, 0..) |*link, link_idx| {
            var offset: usize = 0;
            while (offset < str.len) {
                var region = link.regex.search(
                    str[offset..],
                    .{},
                ) catch |err| switch (err) {
                    error.Mismatch => break,
                    else => return err,
                };
                defer region.deinit();

                // We have a match!
                const offset_start: usize = @intCast(region.starts()[0]);
                const offset_end: usize = @intCast(region.ends()[0]);
                const start = offset + offset_start;
                const end = offset + offset_end;

                // Increment our offset by the number of bytes in the match.
                // We defer this so that we can return the match before
                // modifying the offset.
                defer offset = end;

                // Record the match as a run of cells.
                const cells_start = matches.cells.items.len;
                try matches.cells.appendSlice(alloc, map.items[start..end]);
                try matches.spans.append(alloc, .{
                    .link = @intCast(link_idx),
                    .start = @intCast(cells_start),
                    .end = @intCast(matches.cells.items.len),
                });
            }
        }

        matches.valid = true;
    }

    /// Adds to `result` the cells of every collected match whose link's
    /// highlight conditions hold for this mouse position and these
    /// modifiers. Cheap: no string building, no regex.
    pub fn apply(
        self: *const Set,
        alloc: Allocator,
        matches: *const Matches,
        result: *terminal.RenderState.CellSet,
        mouse_viewport: ?point.Coordinate,
        mouse_mods: inputpkg.Mods,
    ) !void {
        if (!matches.valid) return;
        for (matches.spans.items) |span| {
            // A span from a link set that has since been replaced is
            // never applied: the caller invalidates on a config change,
            // and this bound keeps a missed invalidation from indexing
            // past the new set.
            if (span.link >= self.links.len) continue;
            const cells = matches.cells.items[span.start..span.end];

            // Determine if our highlight conditions are met. We use a
            // switch here instead of an if so that we can get a compile
            // error if any other conditions are added.
            switch (self.links[span.link].highlight) {
                .always => {},
                .always_mods => |v| if (!mouse_mods.equal(v)) continue,
                .hover => {
                    const vp = mouse_viewport orelse continue;
                    if (!containsPoint(cells, vp)) continue;
                },
                .hover_mods => |v| {
                    const vp = mouse_viewport orelse continue;
                    if (!mouse_mods.equal(v)) continue;
                    if (!containsPoint(cells, vp)) continue;
                },
            }

            for (cells) |pt| try result.put(alloc, pt, {});
        }
    }

    fn containsPoint(cells: []const point.Coordinate, vp: point.Coordinate) bool {
        for (cells) |pt| if (pt.eql(vp)) return true;
        return false;
    }
};

/// Every regex link match in the current screen text, independent of the
/// mouse and modifiers. A renderer keeps one across frames and re-collects
/// it only when the text changes: while a link can highlight (Ctrl held
/// over the pane, or an always/hover link configured), building the
/// viewport string and running every regex on every frame was pure waste
/// on all the frames where only the mouse or the cursor moved (T3100).
pub const Matches = struct {
    /// The viewport cells of every match, back to back; `spans` slices it.
    cells: std.ArrayListUnmanaged(point.Coordinate),

    /// One entry per match: which link, and its run in `cells`.
    spans: std.ArrayListUnmanaged(Span),

    /// False until `collect` succeeds, and after `invalidate`.
    valid: bool,

    pub const Span = struct {
        link: u32,
        start: u32,
        end: u32,
    };

    pub const empty: Matches = .{ .cells = .empty, .spans = .empty, .valid = false };

    pub fn deinit(self: *Matches, alloc: Allocator) void {
        self.cells.deinit(alloc);
        self.spans.deinit(alloc);
    }

    /// The screen text (or the link set) changed: the next frame that
    /// can highlight a link must re-collect.
    pub fn invalidate(self: *Matches) void {
        self.valid = false;
    }

    fn clear(self: *Matches) void {
        self.cells.clearRetainingCapacity();
        self.spans.clearRetainingCapacity();
        self.valid = false;
    }
};

test "renderCellMap" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var t: terminal.Terminal = try .init(alloc, .{
        .cols = 5,
        .rows = 3,
    });
    defer t.deinit(alloc);

    var s = t.vtStream();
    defer s.deinit();
    const str = "1ABCD2EFGH\r\n3IJKL";
    s.nextSlice(str);

    var state: terminal.RenderState = .empty;
    defer state.deinit(alloc);
    try state.update(alloc, &t);

    // Get a set
    var set = try Set.fromConfig(alloc, &.{
        .{
            .regex = "AB",
            .action = .{ .open = {} },
            .highlight = .{ .always = {} },
        },

        .{
            .regex = "EF",
            .action = .{ .open = {} },
            .highlight = .{ .always = {} },
        },
    });
    defer set.deinit(alloc);

    // Get our matches
    var result: terminal.RenderState.CellSet = .empty;
    defer result.deinit(alloc);
    try set.renderCellMap(
        alloc,
        &result,
        &state,
        null,
        null,
        .{},
    );
    try testing.expect(!result.contains(.{ .x = 0, .y = 0 }));
    try testing.expect(result.contains(.{ .x = 1, .y = 0 }));
    try testing.expect(result.contains(.{ .x = 2, .y = 0 }));
    try testing.expect(!result.contains(.{ .x = 3, .y = 0 }));
    try testing.expect(result.contains(.{ .x = 1, .y = 1 }));
    try testing.expect(!result.contains(.{ .x = 1, .y = 2 }));
}

test "renderCellMap hover links" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var t: terminal.Terminal = try .init(alloc, .{
        .cols = 5,
        .rows = 3,
    });
    defer t.deinit(alloc);

    var s = t.vtStream();
    defer s.deinit();
    const str = "1ABCD2EFGH\r\n3IJKL";
    s.nextSlice(str);

    var state: terminal.RenderState = .empty;
    defer state.deinit(alloc);
    try state.update(alloc, &t);

    // Get a set
    var set = try Set.fromConfig(alloc, &.{
        .{
            .regex = "AB",
            .action = .{ .open = {} },
            .highlight = .{ .hover = {} },
        },

        .{
            .regex = "EF",
            .action = .{ .open = {} },
            .highlight = .{ .always = {} },
        },
    });
    defer set.deinit(alloc);

    // Not hovering over the first link
    {
        var result: terminal.RenderState.CellSet = .empty;
        defer result.deinit(alloc);
        try set.renderCellMap(
            alloc,
            &result,
            &state,
            null,
            null,
            .{},
        );

        // Test our matches
        try testing.expect(!result.contains(.{ .x = 0, .y = 0 }));
        try testing.expect(!result.contains(.{ .x = 1, .y = 0 }));
        try testing.expect(!result.contains(.{ .x = 2, .y = 0 }));
        try testing.expect(!result.contains(.{ .x = 3, .y = 0 }));
        try testing.expect(result.contains(.{ .x = 1, .y = 1 }));
        try testing.expect(!result.contains(.{ .x = 1, .y = 2 }));
    }

    // Hovering over the first link
    {
        var result: terminal.RenderState.CellSet = .empty;
        defer result.deinit(alloc);
        try set.renderCellMap(
            alloc,
            &result,
            &state,
            null,
            .{ .x = 1, .y = 0 },
            .{},
        );

        // Test our matches
        try testing.expect(!result.contains(.{ .x = 0, .y = 0 }));
        try testing.expect(result.contains(.{ .x = 1, .y = 0 }));
        try testing.expect(result.contains(.{ .x = 2, .y = 0 }));
        try testing.expect(!result.contains(.{ .x = 3, .y = 0 }));
        try testing.expect(result.contains(.{ .x = 1, .y = 1 }));
        try testing.expect(!result.contains(.{ .x = 1, .y = 2 }));
    }
}

test "renderCellMap mods no match" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var t: terminal.Terminal = try .init(alloc, .{
        .cols = 5,
        .rows = 3,
    });
    defer t.deinit(alloc);

    var s = t.vtStream();
    defer s.deinit();
    const str = "1ABCD2EFGH\r\n3IJKL";
    s.nextSlice(str);

    var state: terminal.RenderState = .empty;
    defer state.deinit(alloc);
    try state.update(alloc, &t);

    // Get a set
    var set = try Set.fromConfig(alloc, &.{
        .{
            .regex = "AB",
            .action = .{ .open = {} },
            .highlight = .{ .always = {} },
        },

        .{
            .regex = "EF",
            .action = .{ .open = {} },
            .highlight = .{ .always_mods = .{ .ctrl = true } },
        },
    });
    defer set.deinit(alloc);

    // Get our matches
    var result: terminal.RenderState.CellSet = .empty;
    defer result.deinit(alloc);
    try set.renderCellMap(
        alloc,
        &result,
        &state,
        null,
        null,
        .{},
    );

    // Test our matches
    try testing.expect(!result.contains(.{ .x = 0, .y = 0 }));
    try testing.expect(result.contains(.{ .x = 1, .y = 0 }));
    try testing.expect(result.contains(.{ .x = 2, .y = 0 }));
    try testing.expect(!result.contains(.{ .x = 3, .y = 0 }));
    try testing.expect(!result.contains(.{ .x = 1, .y = 1 }));
    try testing.expect(!result.contains(.{ .x = 1, .y = 2 }));
}

test "canHighlight: each highlight kind against mouse state" {
    const testing = std.testing;
    const alloc = testing.allocator;
    const ctrl: inputpkg.Mods = .{ .ctrl = true };
    const vp: point.Coordinate = .{ .x = 1, .y = 0 };

    var empty = try Set.fromConfig(alloc, &.{});
    defer empty.deinit(alloc);
    try testing.expect(!empty.canHighlight(vp, ctrl));

    var always = try Set.fromConfig(alloc, &.{
        .{ .regex = "AB", .action = .{ .open = {} }, .highlight = .{ .always = {} } },
    });
    defer always.deinit(alloc);
    try testing.expect(always.canHighlight(null, .{}));

    var always_mods = try Set.fromConfig(alloc, &.{
        .{ .regex = "AB", .action = .{ .open = {} }, .highlight = .{ .always_mods = ctrl } },
    });
    defer always_mods.deinit(alloc);
    try testing.expect(!always_mods.canHighlight(vp, .{}));
    try testing.expect(always_mods.canHighlight(null, ctrl));

    var hover = try Set.fromConfig(alloc, &.{
        .{ .regex = "AB", .action = .{ .open = {} }, .highlight = .{ .hover = {} } },
    });
    defer hover.deinit(alloc);
    try testing.expect(!hover.canHighlight(null, ctrl));
    try testing.expect(hover.canHighlight(vp, .{}));

    var hover_mods = try Set.fromConfig(alloc, &.{
        .{ .regex = "AB", .action = .{ .open = {} }, .highlight = .{ .hover_mods = ctrl } },
    });
    defer hover_mods.deinit(alloc);
    try testing.expect(!hover_mods.canHighlight(null, ctrl));
    try testing.expect(!hover_mods.canHighlight(vp, .{}));
    try testing.expect(hover_mods.canHighlight(vp, ctrl));
}

test "renderCellMap builds nothing when no link can highlight (T2971)" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var t: terminal.Terminal = try .init(alloc, .{
        .cols = 5,
        .rows = 3,
    });
    defer t.deinit(alloc);

    var s = t.vtStream();
    defer s.deinit();
    s.nextSlice("1ABCD2EFGH\r\n3IJKL");

    var state: terminal.RenderState = .empty;
    defer state.deinit(alloc);
    try state.update(alloc, &t);

    // The default link shape: highlight on hover with a modifier held.
    var set = try Set.fromConfig(alloc, &.{
        .{
            .regex = "AB",
            .action = .{ .open = {} },
            .highlight = .{ .hover_mods = .{ .ctrl = true } },
        },
    });
    defer set.deinit(alloc);

    // An allocator that fails its first request: building the viewport
    // string or its byte map would surface error.OutOfMemory.
    var failing: std.testing.FailingAllocator = .init(alloc, .{ .fail_index = 0 });
    const fa = failing.allocator();

    var result: terminal.RenderState.CellSet = .empty;
    defer result.deinit(alloc);

    // Hovering without the modifier, and the modifier without hovering:
    // nothing may be allocated for either frame.
    try set.renderCellMap(fa, &result, &state, null, .{ .x = 1, .y = 0 }, .{});
    try set.renderCellMap(fa, &result, &state, null, null, .{ .ctrl = true });
    try testing.expectEqual(@as(usize, 0), failing.allocations);
    try testing.expectEqual(@as(usize, 0), result.count());

    // Positive control: with the modifier held over the link, the same
    // failing allocator is reached (the string writer reports it as its
    // own error), so the skip above was real.
    try testing.expect(!failing.has_induced_failure);
    if (set.renderCellMap(fa, &result, &state, null, .{ .x = 1, .y = 0 }, .{ .ctrl = true })) |_| {
        return error.TestExpectedError;
    } else |_| {}
    try testing.expect(failing.has_induced_failure);
}

test "renderCellMap URL across a TUI hard wrap" {
    // Claude Code broke this URL mid-token over three rows, re-indenting
    // each continuation (a real 100-column render). With the rows' seams
    // the hover highlight covers the whole URL on every row — and none of
    // the margins between.
    const testing = std.testing;
    const alloc = testing.allocator;

    var t: terminal.Terminal = try .init(alloc, .{ .cols = 100, .rows = 4 });
    defer t.deinit(alloc);
    var s = t.vtStream();
    defer s.deinit();
    s.nextSlice("  A very long URL that must wrap: https://github.com/dzearing/ghoztty/blob/main/src/terminal/formatt\r\n  er.zig?plain=1&query=this-is-a-deliberately-long-query-string-that-keeps-going-and-going-past-the-\r\n  right-edge-of-the-pane-for-testing#L1234-L1300 and some trailing text after it.");

    var state: terminal.RenderState = .empty;
    defer state.deinit(alloc);
    try state.update(alloc, &t);

    const pins = state.row_data.items(.pin);
    const seams = try alloc.alloc(?terminal.hard_wrap.Seam, pins.len);
    defer alloc.free(seams);
    try terminal.hard_wrap.seams(alloc, pins[0], seams);

    var set = try Set.fromConfig(alloc, &.{.{
        .regex = @import("../config/url.zig").regex,
        .action = .{ .open = {} },
        .highlight = .{ .hover = {} },
    }});
    defer set.deinit(alloc);

    // Hover the last row: the whole URL lights up.
    var result: terminal.RenderState.CellSet = .empty;
    defer result.deinit(alloc);
    try set.renderCellMap(alloc, &result, &state, seams, .{ .x = 10, .y = 2 }, .{});
    try testing.expect(result.contains(.{ .x = 34, .y = 0 }));
    try testing.expect(result.contains(.{ .x = 99, .y = 0 }));
    try testing.expect(result.contains(.{ .x = 2, .y = 1 }));
    try testing.expect(result.contains(.{ .x = 99, .y = 1 }));
    try testing.expect(result.contains(.{ .x = 47, .y = 2 }));
    try testing.expect(!result.contains(.{ .x = 33, .y = 0 }));
    try testing.expect(!result.contains(.{ .x = 0, .y = 1 }));
    try testing.expect(!result.contains(.{ .x = 1, .y = 2 }));
    try testing.expect(!result.contains(.{ .x = 49, .y = 2 }));

    // Without seams, only the hovered row's fragment matches.
    var plain: terminal.RenderState.CellSet = .empty;
    defer plain.deinit(alloc);
    try set.renderCellMap(alloc, &plain, &state, null, .{ .x = 39, .y = 0 }, .{});
    try testing.expect(plain.contains(.{ .x = 99, .y = 0 }));
    try testing.expect(!plain.contains(.{ .x = 2, .y = 1 }));
}

test "collect once, apply per frame (T3100)" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var t: terminal.Terminal = try .init(alloc, .{
        .cols = 5,
        .rows = 3,
    });
    defer t.deinit(alloc);

    var s = t.vtStream();
    defer s.deinit();
    s.nextSlice("1ABCD2EFGH\r\n3IJKL");

    var state: terminal.RenderState = .empty;
    defer state.deinit(alloc);
    try state.update(alloc, &t);

    var set = try Set.fromConfig(alloc, &.{
        .{
            .regex = "AB",
            .action = .{ .open = {} },
            .highlight = .{ .hover_mods = .{ .ctrl = true } },
        },
        .{
            .regex = "EF",
            .action = .{ .open = {} },
            .highlight = .{ .always = {} },
        },
        .{
            .regex = "IJ",
            .action = .{ .open = {} },
            .highlight = .{ .always_mods = .{ .ctrl = true } },
        },
    });
    defer set.deinit(alloc);

    // One collect, whatever the mouse and mods are.
    var matches: Matches = .empty;
    defer matches.deinit(alloc);
    try set.collect(alloc, alloc, &matches, &state, null);
    try testing.expect(matches.valid);
    try testing.expectEqual(@as(usize, 3), matches.spans.items.len);

    // Every (mouse, mods) frame answers exactly what the uncached path
    // answers for the same text.
    const ctrl: inputpkg.Mods = .{ .ctrl = true };
    const frames = [_]struct { ?point.Coordinate, inputpkg.Mods }{
        .{ null, .{} },
        .{ null, ctrl },
        .{ .{ .x = 1, .y = 0 }, .{} },
        .{ .{ .x = 1, .y = 0 }, ctrl },
        .{ .{ .x = 2, .y = 0 }, ctrl },
        .{ .{ .x = 4, .y = 0 }, ctrl },
        .{ .{ .x = 1, .y = 2 }, ctrl },
    };
    for (frames) |f| {
        var cached: terminal.RenderState.CellSet = .empty;
        defer cached.deinit(alloc);
        try set.apply(alloc, &matches, &cached, f[0], f[1]);

        var fresh: terminal.RenderState.CellSet = .empty;
        defer fresh.deinit(alloc);
        try set.renderCellMap(alloc, &fresh, &state, null, f[0], f[1]);

        try testing.expectEqual(fresh.count(), cached.count());
        for (fresh.keys()) |pt| try testing.expect(cached.contains(pt));
    }

    // Spot checks: Ctrl over "AB" lights AB, EF and IJ; no Ctrl lights EF only.
    {
        var r: terminal.RenderState.CellSet = .empty;
        defer r.deinit(alloc);
        try set.apply(alloc, &matches, &r, .{ .x = 2, .y = 0 }, ctrl);
        try testing.expect(r.contains(.{ .x = 1, .y = 0 }));
        try testing.expect(r.contains(.{ .x = 1, .y = 1 }));
        try testing.expect(r.contains(.{ .x = 1, .y = 2 }));
    }
    {
        var r: terminal.RenderState.CellSet = .empty;
        defer r.deinit(alloc);
        try set.apply(alloc, &matches, &r, .{ .x = 2, .y = 0 }, .{});
        try testing.expect(!r.contains(.{ .x = 1, .y = 0 }));
        try testing.expect(r.contains(.{ .x = 1, .y = 1 }));
        try testing.expect(!r.contains(.{ .x = 1, .y = 2 }));
    }

    // An invalidated cache applies nothing until it is collected again.
    matches.invalidate();
    {
        var r: terminal.RenderState.CellSet = .empty;
        defer r.deinit(alloc);
        try set.apply(alloc, &matches, &r, null, .{});
        try testing.expectEqual(@as(usize, 0), r.count());
    }

    // New text, re-collected: the old matches are gone, the new ones found.
    s.nextSlice("\x1b[2J\x1b[H");
    s.nextSlice("xxEFx");
    try state.update(alloc, &t);
    try set.collect(alloc, alloc, &matches, &state, null);
    {
        var r: terminal.RenderState.CellSet = .empty;
        defer r.deinit(alloc);
        try set.apply(alloc, &matches, &r, null, .{});
        try testing.expect(r.contains(.{ .x = 2, .y = 0 }));
        try testing.expect(r.contains(.{ .x = 3, .y = 0 }));
        try testing.expect(!r.contains(.{ .x = 1, .y = 1 }));
    }
}
