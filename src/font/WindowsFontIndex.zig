//! A process-wide index of the font files in the Windows Fonts folders,
//! for the `freetype_windows` discovery backend (T3011).
//!
//! Before this, every discovery query walked the system and per-user
//! Fonts folders and opened each `.ttf`/`.otf`/`.ttc` with FreeType until
//! one matched. A codepoint no installed font covers matched nothing, so it
//! opened every face on the box: about 45 ms per first-seen missing
//! codepoint, paid while the shared grid holds its exclusive lock, so every
//! pane on that grid stalled with it. Printing a few hundred distinct
//! uncovered codepoints cost seconds.
//!
//! The index opens each face once, records its family names and the exact
//! set of codepoints its unicode cmap maps (as sorted inclusive ranges), and
//! answers family and codepoint queries from memory. Discovery then opens
//! only the faces the index names, and re-checks each against the real face,
//! so the index can only make a query faster, never answer it differently.
//!
//! It is rebuilt when either folder's last-write time moves, which is what
//! installing or removing a font does (the folder gains or loses an entry).
//! That check is a directory stat per query, and queries only happen on a
//! grid cache miss. Builds only ever run on the `font-index` thread, and no
//! query waits for one (T3149): `prewarm` starts the first at app launch,
//! a query made before it lands probes the folders directly, and a query
//! made after a font install answers from the old snapshot plus the new
//! files while the rebuild runs. Before, the first window with
//! `font-family` set waited 60-75 ms on the GUI thread for a whole build,
//! and a rebuild ran inside the grid's exclusive lock.
const WindowsFontIndex = @This();

const std = @import("std");
const thread_stack = @import("../os/thread_stack.zig");
const Allocator = std.mem.Allocator;
const freetype = @import("freetype");
const font = @import("main.zig");
const Face = font.Face;
const Library = font.Library;

const log = std.log.scoped(.font_index);

/// One inclusive codepoint range a face's unicode cmap covers.
pub const Range = struct { lo: u32, hi: u32 };

/// One face (a file plus a face index into it) the index knows about.
pub const Entry = struct {
    path: [:0]const u8,
    face_index: i32,
    /// FreeType's family_name, or "" when the face has none.
    family: []const u8,
    /// The SFNT name table's font family entry, or "" when absent.
    sfnt_family: []const u8,
    /// Sorted, non-overlapping, non-adjacent inclusive ranges.
    ranges: []const Range,
    /// The face's style, from FreeType's style flags (which it derives from
    /// the OS/2 fsSelection and head macStyle bits).
    style: Style = .{},

    pub fn covers(self: *const Entry, cp: u32) bool {
        return rangesContain(self.ranges, cp);
    }

    pub fn familyMatches(self: *const Entry, family: []const u8) bool {
        return (self.family.len > 0 and std.ascii.eqlIgnoreCase(self.family, family)) or
            (self.sfnt_family.len > 0 and std.ascii.eqlIgnoreCase(self.sfnt_family, family));
    }
};

/// The bold/italic style a face has, or a query wants (T3070).
pub const Style = struct {
    bold: bool = false,
    italic: bool = false,

    /// How well a face of style `self` serves a query for `want`; higher is
    /// better. Italic outranks bold, the same weighting the CoreText scorer
    /// uses: a face slanted when it should not be (or upright when it should
    /// slant) is a bigger miss than one a weight off.
    pub fn score(self: Style, want: Style) u8 {
        var s: u8 = 0;
        if (self.italic == want.italic) s += 2;
        if (self.bold == want.bold) s += 1;
        return s;
    }
};

/// FreeType's FT_STYLE_FLAG_ITALIC and FT_STYLE_FLAG_BOLD.
const ft_style_italic: c_long = 1;
const ft_style_bold: c_long = 2;

/// A face discovery should open: the caller owns `path`.
pub const Candidate = struct {
    path: [:0]const u8,
    face_index: i32,

    pub fn deinit(self: Candidate, alloc: Allocator) void {
        alloc.free(self.path);
    }
};

/// The last-write time of every indexed folder, in folder order; 0 for a
/// folder that does not exist (so creating it later reads as a change).
const Stamp = struct {
    mtimes: [max_dirs]i128 = @splat(0),

    fn eql(a: Stamp, b: Stamp) bool {
        return std.mem.eql(i128, &a.mtimes, &b.mtimes);
    }
};

const max_dirs = 4;

const Snapshot = struct {
    arena: std.heap.ArenaAllocator,
    entries: []const Entry,
    /// Every font file the build looked at, whether or not a face in it
    /// opened. A query against a stale snapshot probes only the files that
    /// are not in here, which is what a font install adds (T3149).
    files: std.StringHashMapUnmanaged(void) = .empty,
    stamp: Stamp,
    /// The index's own hold while this is current, plus one per query
    /// reading it outside the mutex. Guarded by the index mutex; the
    /// snapshot is freed when it reaches zero.
    refs: u32 = 1,

    fn destroy(self: *Snapshot) void {
        var arena = self.arena;
        arena.deinit();
    }
};

/// One face a query matched, before ordering. `path` is owned.
const Match = struct {
    path: [:0]const u8,
    face_index: i32,
    style: Style,
};

/// The folders to index, in the order discovery has always walked them.
dirs: []const []const u8,
/// Backs snapshots and their contents. Must be thread-safe: the build
/// thread allocates with it.
alloc: Allocator,
/// Guards `snapshot`, every snapshot's `refs`, `building` and `builds`.
/// Never held across a build or a probe (T3149).
mutex: std.Thread.Mutex = .{},
snapshot: ?*Snapshot = null,
/// A build thread is running. At most one at a time.
building: bool = false,
/// Signalled whenever a build thread finishes, installed or not.
built: std.Thread.Condition = .{},
/// Set once any snapshot is installed; a probe made while there is none
/// polls it without the mutex and gives up when it flips.
ready: std.atomic.Value(bool) = .init(false),
/// How many times a snapshot has been built (tests read this).
builds: u32 = 0,
/// Tests only: a build thread waits on this before it starts, so a test can
/// prove a query answered without waiting for a build.
build_gate: ?*std.Thread.ResetEvent = null,

pub fn init(alloc: Allocator, dirs: []const []const u8) WindowsFontIndex {
    std.debug.assert(dirs.len <= max_dirs);
    return .{ .alloc = alloc, .dirs = dirs };
}

pub fn deinit(self: *WindowsFontIndex) void {
    self.mutex.lock();
    defer self.mutex.unlock();
    while (self.building) self.built.wait(&self.mutex);
    if (self.snapshot) |s| self.dropLocked(s);
    self.snapshot = null;
}

/// The faces matching `family` (when non-null) whose cmap maps `codepoint`
/// (when non-zero), best match for `style` first and in folder-walk order
/// within the same match (T3070: before this a bold or italic query got
/// whichever face of the family the folder listed first). The caller owns
/// the slice and each candidate's path.
///
/// Never waits for a build (T3149). With a current snapshot it answers from
/// memory. With a stale one (a font was installed or removed) it answers
/// from the old snapshot plus a probe of only the files that snapshot never
/// saw, and a build thread brings the snapshot up to date. With none yet
/// (the first query after launch) it probes the folders directly, the way
/// discovery did before the index existed: a family query stops at the
/// first face of exactly the wanted style, and any probe gives up and
/// answers from the snapshot the moment one is installed. A removed font
/// still listed by a stale snapshot fails discovery's re-open, so every
/// path gives the answer a fresh index would, in at most a different order
/// among the newly installed faces. The one gap: a file overwritten in place
/// under the same name answers as its old self until the rebuild lands,
/// tens of milliseconds later.
pub fn candidates(
    self: *WindowsFontIndex,
    alloc: Allocator,
    family: ?[]const u8,
    codepoint: u32,
    style: Style,
) Allocator.Error![]Candidate {
    var matches: std.ArrayList(Match) = .empty;
    defer {
        for (matches.items) |m| alloc.free(m.path);
        matches.deinit(alloc);
    }

    while (true) {
        const stamp = self.readStamp();
        const snap = self.acquire(stamp);
        defer if (snap) |s| self.release(s);

        if (snap) |s| for (s.entries) |*e| {
            if (family) |f| if (!e.familyMatches(f)) continue;
            if (codepoint != 0 and !e.covers(codepoint)) continue;
            const path = try alloc.dupeZ(u8, e.path);
            errdefer alloc.free(path);
            try matches.append(alloc, .{ .path = path, .face_index = e.face_index, .style = e.style });
        };

        const current = if (snap) |s| s.stamp.eql(stamp) else false;
        if (current) break;
        switch (try self.probe(alloc, &matches, snap, family, codepoint, style)) {
            .complete => break,
            // A snapshot arrived mid-probe: answer from it instead.
            .superseded => {
                for (matches.items) |m| alloc.free(m.path);
                matches.clearRetainingCapacity();
            },
        }
    }

    // Stable, so faces that match equally keep walk order. A codepoint-only
    // query can match hundreds of faces, so not insertion.
    std.sort.block(Match, matches.items, style, struct {
        fn better(want: Style, a: Match, b: Match) bool {
            return a.style.score(want) > b.style.score(want);
        }
    }.better);

    const list = try alloc.alloc(Candidate, matches.items.len);
    for (matches.items, list) |m, *c| c.* = .{ .path = m.path, .face_index = m.face_index };
    matches.clearRetainingCapacity(); // the paths now belong to `list`
    return list;
}

/// Start the first build on a background thread if there is no snapshot
/// and none is being built. Returns at once.
pub fn warm(self: *WindowsFontIndex) void {
    self.mutex.lock();
    defer self.mutex.unlock();
    if (self.snapshot == null) self.startBuildLocked();
}

/// Bring the snapshot up to date and wait for it. For tests and callers
/// that want a deterministic snapshot; queries never do this.
pub fn refresh(self: *WindowsFontIndex) void {
    self.mutex.lock();
    defer self.mutex.unlock();
    while (true) {
        if (self.snapshot) |s| if (s.stamp.eql(self.readStamp())) return;
        if (!self.building) {
            self.startBuildLocked();
            if (!self.building) return; // the thread would not start
        }
        while (self.building) self.built.wait(&self.mutex);
    }
}

/// Wait for any running build to finish (tests).
pub fn waitIdle(self: *WindowsFontIndex) void {
    self.mutex.lock();
    defer self.mutex.unlock();
    while (self.building) self.built.wait(&self.mutex);
}

/// Take a hold on the current snapshot (null when there is none yet), and
/// start a build when it is missing or older than `stamp`.
fn acquire(self: *WindowsFontIndex, stamp: Stamp) ?*Snapshot {
    self.mutex.lock();
    defer self.mutex.unlock();
    const snap = self.snapshot;
    if (snap == null or !snap.?.stamp.eql(stamp)) self.startBuildLocked();
    if (snap) |s| s.refs += 1;
    return snap;
}

fn release(self: *WindowsFontIndex, snap: *Snapshot) void {
    self.mutex.lock();
    defer self.mutex.unlock();
    self.dropLocked(snap);
}

fn dropLocked(self: *WindowsFontIndex, snap: *Snapshot) void {
    snap.refs -= 1;
    if (snap.refs > 0) return;
    snap.destroy();
    self.alloc.destroy(snap);
}

fn startBuildLocked(self: *WindowsFontIndex) void {
    if (self.building) return;
    const thread = std.Thread.spawn(thread_stack.config, buildMain, .{self}) catch |err| {
        // Queries keep answering by probing; the next one tries again.
        log.warn("font index build thread failed err={}", .{err});
        return;
    };
    self.building = true;
    thread.setName("font-index") catch {};
    thread.detach();
}

fn buildMain(self: *WindowsFontIndex) void {
    if (self.build_gate) |g| g.wait();
    const fresh: ?*Snapshot = self.build(self.readStamp()) catch |err| fresh: {
        log.warn("font index build failed err={}", .{err});
        break :fresh null;
    };

    // Nothing may touch `self` after the unlock: `deinit` returns as soon
    // as it sees `building` clear.
    self.mutex.lock();
    defer self.mutex.unlock();
    if (fresh) |s| {
        if (self.snapshot) |old| self.dropLocked(old);
        self.snapshot = s;
        self.builds += 1;
        self.ready.store(true, .release);
    }
    self.building = false;
    self.built.broadcast();
}

fn readStamp(self: *const WindowsFontIndex) Stamp {
    var stamp: Stamp = .{};
    for (self.dirs, 0..) |path, i| {
        var dir = std.fs.openDirAbsolute(path, .{}) catch continue;
        defer dir.close();
        const st = dir.stat() catch continue;
        stamp.mtimes[i] = st.mtime;
    }
    return stamp;
}

/// What one opened face says about itself, as the index and a probe both
/// read it.
const FaceInfo = struct {
    family: []const u8,
    sfnt_family: []const u8,
    style: Style,

    fn read(face: *const Face, name_buf: []u8) FaceInfo {
        const handle = face.face.handle;
        return .{
            .family = if (handle.*.family_name) |f| std.mem.span(@as([*:0]const u8, f)) else "",
            .sfnt_family = face.name(name_buf) catch "",
            .style = .{
                .bold = handle.*.style_flags & ft_style_bold != 0,
                .italic = handle.*.style_flags & ft_style_italic != 0,
            },
        };
    }

    fn familyMatches(self: FaceInfo, family: []const u8) bool {
        const e: Entry = .{
            .path = "",
            .face_index = 0,
            .family = self.family,
            .sfnt_family = self.sfnt_family,
            .ranges = &.{},
        };
        return e.familyMatches(family);
    }
};

/// How many faces to try in a file: a collection holds several, and the
/// probe stops at the first that will not open.
fn maxFaces(name: []const u8) i32 {
    return if (std.ascii.endsWithIgnoreCase(name, ".ttc")) 16 else 1;
}

const ProbeResult = enum { complete, superseded };

/// Open font files directly and append the faces that match, skipping every
/// file `known` already indexed. With no `known` snapshot this is the whole
/// folder walk: a family query stops at the first face of exactly the
/// wanted style, and the walk gives up (`superseded`) as soon as a build
/// installs a snapshot.
fn probe(
    self: *WindowsFontIndex,
    alloc: Allocator,
    out: *std.ArrayList(Match),
    known: ?*const Snapshot,
    family: ?[]const u8,
    codepoint: u32,
    want: Style,
) Allocator.Error!ProbeResult {
    var lib = Library.init(alloc) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            log.warn("font index probe: freetype init failed err={}", .{err});
            return .complete;
        },
    };
    defer lib.deinit();

    const perfect = want.score(want);
    for (self.dirs) |dir_path| {
        var dir = std.fs.openDirAbsolute(dir_path, .{ .iterate = true }) catch continue;
        defer dir.close();
        var it = dir.iterate();
        while (it.next() catch null) |entry| {
            if (entry.kind != .file) continue;
            if (!isFontFile(entry.name)) continue;
            if (known == null and self.ready.load(.acquire)) return .superseded;

            const path = try std.fmt.allocPrintSentinel(alloc, "{s}\\{s}", .{ dir_path, entry.name }, 0);
            defer alloc.free(path);
            if (known) |s| if (s.files.contains(path)) continue;

            var face_index: i32 = 0;
            while (face_index < maxFaces(entry.name)) : (face_index += 1) {
                var face = Face.initFile(lib, path, face_index, .{
                    .size = .{ .points = 12 },
                }) catch break;
                defer face.deinit();

                var name_buf: [256]u8 = undefined;
                const info = FaceInfo.read(&face, &name_buf);
                if (family) |f| if (!info.familyMatches(f)) continue;
                if (codepoint != 0 and face.glyphIndex(codepoint) == null) continue;

                const owned = try alloc.dupeZ(u8, path);
                errdefer alloc.free(owned);
                try out.append(alloc, .{ .path = owned, .face_index = face_index, .style = info.style });
                if (known == null and family != null and info.style.score(want) == perfect)
                    return .complete;
            }
        }
    }
    return .complete;
}

fn build(self: *WindowsFontIndex, stamp: Stamp) Allocator.Error!*Snapshot {
    var timer = std.time.Timer.start() catch null;

    const snap = try self.alloc.create(Snapshot);
    errdefer self.alloc.destroy(snap);
    snap.* = .{
        .arena = .init(self.alloc),
        .entries = &.{},
        .stamp = stamp,
    };
    errdefer snap.arena.deinit();
    const arena = snap.arena.allocator();

    // A private FreeType library: this runs on the build thread while the
    // grid's own library is in use.
    var lib = Library.init(self.alloc) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            log.warn("font index: freetype init failed err={}", .{err});
            return snap;
        },
    };
    defer lib.deinit();

    var entries: std.ArrayList(Entry) = .empty;
    var ranges: std.ArrayList(Range) = .empty;
    defer ranges.deinit(self.alloc);

    for (self.dirs) |dir_path| {
        var dir = std.fs.openDirAbsolute(dir_path, .{ .iterate = true }) catch continue;
        defer dir.close();
        var it = dir.iterate();
        while (it.next() catch null) |entry| {
            if (entry.kind != .file) continue;
            if (!isFontFile(entry.name)) continue;

            const path = try std.fmt.allocPrintSentinel(
                arena,
                "{s}\\{s}",
                .{ dir_path, entry.name },
                0,
            );
            try snap.files.put(arena, path, {});

            // Same probe discovery always made: stop at the first face
            // that will not open (past the end of a collection, or a face
            // with no unicode cmap).
            var face_index: i32 = 0;
            while (face_index < maxFaces(entry.name)) : (face_index += 1) {
                var face = Face.initFile(lib, path, face_index, .{
                    .size = .{ .points = 12 },
                }) catch break;
                defer face.deinit();

                ranges.clearRetainingCapacity();
                try collectRanges(self.alloc, face.face.handle, &ranges);

                var name_buf: [256]u8 = undefined;
                const info = FaceInfo.read(&face, &name_buf);
                try entries.append(arena, .{
                    .path = path,
                    .face_index = face_index,
                    .family = try arena.dupe(u8, info.family),
                    .sfnt_family = try arena.dupe(u8, info.sfnt_family),
                    .ranges = try arena.dupe(Range, ranges.items),
                    .style = info.style,
                });
            }
        }
    }

    snap.entries = entries.items;
    if (timer) |*t| log.info("font index built faces={} ms={}", .{
        entries.items.len,
        t.read() / std.time.ns_per_ms,
    });
    return snap;
}

/// Walk the face's selected (unicode) charmap in ascending order, folding
/// consecutive codepoints into ranges. This is the same table
/// `Face.glyphIndex` reads, so `covers` agrees with it exactly.
fn collectRanges(
    alloc: Allocator,
    handle: freetype.c.FT_Face,
    out: *std.ArrayList(Range),
) Allocator.Error!void {
    var gindex: freetype.c.FT_UInt = 0;
    var cp = freetype.c.FT_Get_First_Char(handle, &gindex);
    while (gindex != 0) {
        try appendCodepoint(alloc, out, @intCast(cp));
        cp = freetype.c.FT_Get_Next_Char(handle, cp, &gindex);
    }
}

/// Add `cp` to a sorted range list, extending the last range when it is
/// adjacent. Codepoints must arrive in ascending order.
fn appendCodepoint(alloc: Allocator, out: *std.ArrayList(Range), cp: u32) Allocator.Error!void {
    if (out.items.len > 0) {
        const last = &out.items[out.items.len - 1];
        if (cp <= last.hi) return; // duplicate (a broken cmap); already covered
        if (cp == last.hi + 1) {
            last.hi = cp;
            return;
        }
    }
    try out.append(alloc, .{ .lo = cp, .hi = cp });
}

fn rangesContain(ranges: []const Range, cp: u32) bool {
    var lo: usize = 0;
    var hi: usize = ranges.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const r = ranges[mid];
        if (cp < r.lo) {
            hi = mid;
        } else if (cp > r.hi) {
            lo = mid + 1;
        } else return true;
    }
    return false;
}

pub fn isFontFile(name: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(name, ".ttf") or
        std.ascii.endsWithIgnoreCase(name, ".ttc") or
        std.ascii.endsWithIgnoreCase(name, ".otf");
}

// ---------------------------------------------------------------------------
// The process-wide index over the real Windows Fonts folders.

var global_once = std.once(globalInit);
var global: ?WindowsFontIndex = null;
var global_dirs: [2][]const u8 = undefined;

fn globalInit() void {
    const alloc = std.heap.smp_allocator;
    var n: usize = 0;
    if (std.process.getEnvVarOwned(alloc, "SYSTEMROOT")) |root| {
        defer alloc.free(root);
        if (std.fmt.allocPrint(alloc, "{s}\\Fonts", .{root})) |p| {
            global_dirs[n] = p;
            n += 1;
        } else |_| {}
    } else |_| {}
    if (std.process.getEnvVarOwned(alloc, "LOCALAPPDATA")) |local| {
        defer alloc.free(local);
        if (std.fmt.allocPrint(alloc, "{s}\\Microsoft\\Windows\\Fonts", .{local})) |p| {
            global_dirs[n] = p;
            n += 1;
        } else |_| {}
    } else |_| {}
    global = .init(alloc, global_dirs[0..n]);
}

/// The index over the system and per-user Fonts folders. Lives for the
/// process.
pub fn shared() *WindowsFontIndex {
    global_once.call();
    return &global.?;
}

/// Start building the shared index on a background thread. Cheap and
/// idempotent: the app calls it at launch, before config load, so the build
/// overlaps startup (T3149), and discovery calls it again when it is
/// created. Queries made before it finishes never wait for it.
pub fn prewarm() void {
    shared().warm();
}

// ---------------------------------------------------------------------------
// Tests

const testing = std.testing;

test "ranges fold ascending codepoints and answer membership" {
    const alloc = testing.allocator;
    var list: std.ArrayList(Range) = .empty;
    defer list.deinit(alloc);
    for ([_]u32{ 0x20, 0x21, 0x22, 0x22, 0x41, 0x4E00, 0x4E01 }) |cp|
        try appendCodepoint(alloc, &list, cp);

    try testing.expectEqual(@as(usize, 3), list.items.len);
    try testing.expectEqual(Range{ .lo = 0x20, .hi = 0x22 }, list.items[0]);
    try testing.expectEqual(Range{ .lo = 0x41, .hi = 0x41 }, list.items[1]);
    try testing.expectEqual(Range{ .lo = 0x4E00, .hi = 0x4E01 }, list.items[2]);

    for ([_]u32{ 0x20, 0x21, 0x22, 0x41, 0x4E00, 0x4E01 }) |cp|
        try testing.expect(rangesContain(list.items, cp));
    for ([_]u32{ 0, 0x1F, 0x23, 0x40, 0x42, 0x4DFF, 0x4E02, 0x10FFFD }) |cp|
        try testing.expect(!rangesContain(list.items, cp));
    try testing.expect(!rangesContain(&.{}, 0x41));
}

fn writeFont(dir: std.fs.Dir, name: []const u8, bytes: []const u8) !void {
    var f = try dir.createFile(name, .{});
    defer f.close();
    try f.writeAll(bytes);
}

test "index answers family and codepoint queries and sees a newly installed font" {
    if (font.options.backend != .freetype_windows) return error.SkipZigTest;
    const embedded = @import("embedded.zig");
    const alloc = testing.allocator;

    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);

    try writeFont(tmp.dir, "mono.ttf", embedded.regular);
    try writeFont(tmp.dir, "notes.txt", "not a font");

    const dirs = [_][]const u8{dir_path};
    var index: WindowsFontIndex = .init(alloc, &dirs);
    defer index.deinit();
    index.refresh();

    {
        const got = try index.candidates(alloc, "JetBrains Mono", 0, .{});
        defer {
            for (got) |c| c.deinit(alloc);
            alloc.free(got);
        }
        try testing.expectEqual(@as(usize, 1), got.len);
        try testing.expect(std.mem.endsWith(u8, got[0].path, "mono.ttf"));
        try testing.expectEqual(@as(i32, 0), got[0].face_index);
    }
    {
        // A codepoint the font maps, and one no font maps.
        const hit = try index.candidates(alloc, null, 'A', .{});
        defer {
            for (hit) |c| c.deinit(alloc);
            alloc.free(hit);
        }
        try testing.expectEqual(@as(usize, 1), hit.len);
        const miss = try index.candidates(alloc, null, 0x10FFFD, .{});
        defer alloc.free(miss);
        try testing.expectEqual(@as(usize, 0), miss.len);
        const wrong_family = try index.candidates(alloc, "No Such Family", 'A', .{});
        defer alloc.free(wrong_family);
        try testing.expectEqual(@as(usize, 0), wrong_family.len);
    }
    // Queries against an unchanged folder reuse the one build.
    try testing.expectEqual(@as(u32, 1), index.builds);

    // U+F120 (Font Awesome's terminal icon) is in the nerd symbols font
    // and not in JetBrains Mono (which does carry the powerline arrows, so
    // those would not prove anything). Pin that before relying on it.
    const nerd_only: u32 = 0xF120;
    {
        const none_yet = try index.candidates(alloc, null, nerd_only, .{});
        defer alloc.free(none_yet);
        try testing.expectEqual(@as(usize, 0), none_yet.len);
    }

    // Installing a font changes the folder, and the next query sees it -
    // before the rebuild has run (T3149): hold the build thread at its gate,
    // so the answer can only have come from probing the new file.
    var gate: std.Thread.ResetEvent = .{};
    index.build_gate = &gate;
    defer gate.set();
    // NTFS stamps the folder at 100ns resolution, but a coarser filesystem
    // could land both writes in one tick; wait it out rather than flake.
    const before = index.readStamp();
    var tries: usize = 0;
    while (true) : (tries += 1) {
        try writeFont(tmp.dir, if (tries == 0) "symbols.ttf" else "symbols2.ttf", embedded.symbols_nerd_font);
        if (!index.readStamp().eql(before) or tries > 20) break;
        std.Thread.sleep(50 * std.time.ns_per_ms);
    }
    {
        const got = try index.candidates(alloc, null, nerd_only, .{});
        defer {
            for (got) |c| c.deinit(alloc);
            alloc.free(got);
        }
        try testing.expect(got.len >= 1);
        try testing.expect(std.mem.indexOf(u8, got[0].path, "symbols") != null);
    }
    // The query did not build: the rebuild it started is still at the gate.
    try testing.expectEqual(@as(u32, 1), index.builds);
    gate.set();
    index.waitIdle();
    try testing.expectEqual(@as(u32, 2), index.builds);
    {
        // And the rebuilt snapshot answers the same.
        const got = try index.candidates(alloc, null, nerd_only, .{});
        defer {
            for (got) |c| c.deinit(alloc);
            alloc.free(got);
        }
        try testing.expect(got.len >= 1);
        try testing.expect(std.mem.indexOf(u8, got[0].path, "symbols") != null);
    }
    try testing.expectEqual(@as(u32, 2), index.builds);
}

test "a query before the first build answers by probing, without waiting for it (T3149)" {
    if (font.options.backend != .freetype_windows) return error.SkipZigTest;
    const embedded = @import("embedded.zig");
    const alloc = testing.allocator;

    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);

    try writeFont(tmp.dir, "a-bold-italic.ttf", embedded.bold_italic);
    try writeFont(tmp.dir, "b-italic.ttf", embedded.italic);
    try writeFont(tmp.dir, "c-bold.ttf", embedded.bold);
    try writeFont(tmp.dir, "d-regular.ttf", embedded.regular);
    try writeFont(tmp.dir, "symbols.ttf", embedded.symbols_nerd_font);

    const dirs = [_][]const u8{dir_path};
    var index: WindowsFontIndex = .init(alloc, &dirs);
    defer index.deinit();

    // Every build is held at the gate for the whole test, so each answer
    // below came from a probe of the folder.
    var gate: std.Thread.ResetEvent = .{};
    index.build_gate = &gate;
    defer gate.set();

    // A family query gets the face of exactly the wanted style first.
    const cases = [_]struct { want: Style, file: []const u8 }{
        .{ .want = .{}, .file = "d-regular.ttf" },
        .{ .want = .{ .bold = true }, .file = "c-bold.ttf" },
        .{ .want = .{ .italic = true }, .file = "b-italic.ttf" },
        .{ .want = .{ .bold = true, .italic = true }, .file = "a-bold-italic.ttf" },
    };
    for (cases) |case| {
        const got = try index.candidates(alloc, "JetBrains Mono", 0, case.want);
        defer {
            for (got) |c| c.deinit(alloc);
            alloc.free(got);
        }
        try testing.expect(got.len >= 1);
        try testing.expect(std.mem.endsWith(u8, got[0].path, case.file));
    }

    // A codepoint query lists every face that maps it, and nothing else.
    {
        const got = try index.candidates(alloc, null, 0xF120, .{});
        defer {
            for (got) |c| c.deinit(alloc);
            alloc.free(got);
        }
        try testing.expectEqual(@as(usize, 1), got.len);
        try testing.expect(std.mem.endsWith(u8, got[0].path, "symbols.ttf"));
        const miss = try index.candidates(alloc, null, 0x10FFFD, .{});
        defer alloc.free(miss);
        try testing.expectEqual(@as(usize, 0), miss.len);
    }

    // None of that built anything; the one build it asked for is waiting.
    try testing.expectEqual(@as(u32, 0), index.builds);
    try testing.expect(index.snapshot == null);
    gate.set();
    index.waitIdle();
    try testing.expectEqual(@as(u32, 1), index.builds);

    // The snapshot then gives the same first answer.
    const got = try index.candidates(alloc, "JetBrains Mono", 0, .{ .bold = true });
    defer {
        for (got) |c| c.deinit(alloc);
        alloc.free(got);
    }
    try testing.expectEqual(@as(usize, 4), got.len);
    try testing.expect(std.mem.endsWith(u8, got[0].path, "c-bold.ttf"));
}

test "style score prefers the exact style and ranks italic above bold" {
    const want_bold: Style = .{ .bold = true };
    try testing.expect(want_bold.score(want_bold) > (Style{}).score(want_bold));
    // A bold query would rather have the regular face than the italic one.
    try testing.expect((Style{}).score(want_bold) > (Style{ .italic = true }).score(want_bold));
    const want_bi: Style = .{ .bold = true, .italic = true };
    try testing.expect((Style{ .italic = true }).score(want_bi) > (Style{ .bold = true }).score(want_bi));
}

test "a styled query gets the matching face of the family first (T3070)" {
    if (font.options.backend != .freetype_windows) return error.SkipZigTest;
    const embedded = @import("embedded.zig");
    const alloc = testing.allocator;

    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);

    // Named so the folder walk is unlikely to list the face a query wants
    // first; the assertions do not depend on the walk order either way.
    try writeFont(tmp.dir, "a-bold-italic.ttf", embedded.bold_italic);
    try writeFont(tmp.dir, "b-italic.ttf", embedded.italic);
    try writeFont(tmp.dir, "c-bold.ttf", embedded.bold);
    try writeFont(tmp.dir, "d-regular.ttf", embedded.regular);

    const dirs = [_][]const u8{dir_path};
    var index: WindowsFontIndex = .init(alloc, &dirs);
    defer index.deinit();
    index.refresh();

    const cases = [_]struct { want: Style, file: []const u8 }{
        .{ .want = .{}, .file = "d-regular.ttf" },
        .{ .want = .{ .bold = true }, .file = "c-bold.ttf" },
        .{ .want = .{ .italic = true }, .file = "b-italic.ttf" },
        .{ .want = .{ .bold = true, .italic = true }, .file = "a-bold-italic.ttf" },
    };
    for (cases) |case| {
        const got = try index.candidates(alloc, "JetBrains Mono", 'A', case.want);
        defer {
            for (got) |c| c.deinit(alloc);
            alloc.free(got);
        }
        // Every face of the family is still a candidate; only the order moved.
        try testing.expectEqual(@as(usize, 4), got.len);
        try testing.expect(std.mem.endsWith(u8, got[0].path, case.file));
    }
}

test "index agrees with opening every face, on the real Fonts folders" {
    if (font.options.backend != .freetype_windows) return error.SkipZigTest;
    const alloc = testing.allocator;
    const index = shared();

    var lib = try Library.init(alloc);
    defer lib.deinit();

    // For each probe codepoint, every candidate the index names must really
    // map it (no false positives); exactness in the other direction is
    // `collectRanges` reading the same cmap `glyphIndex` does.
    for ([_]u32{ 'A', 0x4E00, 0x0E01, 0x2603, 0x10FFFD }) |cp| {
        const got = try index.candidates(alloc, null, cp, .{});
        defer {
            for (got) |c| c.deinit(alloc);
            alloc.free(got);
        }
        if (cp == 'A') try testing.expect(got.len > 0);
        if (cp == 0x10FFFD) try testing.expectEqual(@as(usize, 0), got.len);
        for (got[0..@min(got.len, 8)]) |c| {
            var face = try Face.initFile(lib, c.path, c.face_index, .{ .size = .{ .points = 12 } });
            defer face.deinit();
            try testing.expect(face.glyphIndex(cp) != null);
        }
    }
}
