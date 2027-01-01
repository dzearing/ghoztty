//! A flight recorder for the GPU work every pane does (T4680).
//!
//! THE DEFECT this exists for: on 2026-12-30 the NVIDIA driver reset twice
//! with 50 pane contexts open. Both renderer logs end in "graphics device lost
//! (guilty)" with no time and no pane on any line before it, so nobody could
//! say which pane, or which graphics call, the GPU hung on.
//!
//! HOW IT ANSWERS THAT. Each renderer notes when it begins and ends a call
//! that can block on the GPU. A hang stops every pane at its next such call
//! until Windows resets the engine (about two seconds), so the marks go quiet
//! during the hang, and the ring still holds what led up to it when the first
//! pane reports the loss. The report names the calls that stalled, the one
//! that stalled FIRST, and the last marks before it. The first stall is where
//! to look, not proof: a pane can block on work another pane submitted.
//!
//! Always on, in release builds too: a mark is a clock read and three atomic
//! stores beside a `glFinish`. Times are wall-clock UTC, so a report can be
//! laid beside the System event log's nvlddmkm entries.
//!
//! The ring and the analysis touch no Windows API and are tested in both lanes.

const std = @import("std");

const log = std.log.scoped(.gl_trace);

/// What a pane was doing. Named for the log, which a person reads.
pub const Op = enum(u7) {
    /// Issuing the frame's draw calls.
    draw,
    /// `glFinish` after them: where a hung GPU is normally waited on.
    finish,
    /// Readying and locking the texture shared with the swap chain.
    lock,
    /// Making the pane's swap chain and opening its interop device.
    chain,
    /// Unlocking that texture, copying it and presenting.
    present,
    /// Freeing an idle or hidden pane's targets.
    release,
    /// Making a GL context. No pane exists yet, so it is logged as pane 0.
    context,
    /// The window presenter composing its panes (pane = the window).
    compose,
};

pub const Phase = enum(u1) { begin, end };

pub const Mark = struct {
    us: i64,
    pane: u32,
    op: Op,
    phase: Phase,
};

const Packed = packed struct(u64) {
    /// Ring index + 1, so a zeroed slot matches nothing and a slot another
    /// writer has since taken is seen to have changed.
    seq: u24,
    pane: u32,
    op: u7,
    phase: u1,
};

pub const Ring = struct {
    /// About a dozen frames each for 80 panes.
    pub const capacity = 4096;

    const Slot = struct {
        what: std.atomic.Value(u64) = .init(0),
        us: std.atomic.Value(i64) = .init(0),
    };

    next: std.atomic.Value(usize) = .init(0),
    slots: [capacity]Slot = @splat(.{}),

    pub fn add(self: *Ring, m: Mark) void {
        const i = self.next.fetchAdd(1, .monotonic);
        const s = &self.slots[i % capacity];
        s.what.store(0, .release);
        s.us.store(m.us, .release);
        s.what.store(@bitCast(Packed{
            .seq = seqOf(i),
            .pane = m.pane,
            .op = @intFromEnum(m.op),
            .phase = @intFromEnum(m.phase),
        }), .release);
    }

    fn seqOf(i: usize) u24 {
        return @truncate(i +% 1);
    }

    /// Copy the marks out, oldest first, while writers carry on. A slot being
    /// written is skipped rather than read half old and half new.
    pub fn snapshot(self: *Ring, out: *[capacity]Mark) []Mark {
        const last = self.next.load(.acquire);
        var n: usize = 0;
        for (last -| capacity..last) |i| {
            const s = &self.slots[i % capacity];
            const raw = s.what.load(.acquire);
            const us = s.us.load(.acquire);
            if (raw == 0 or s.what.load(.acquire) != raw) continue;
            const p: Packed = @bitCast(raw);
            if (p.seq != seqOf(i)) continue;
            out[n] = .{
                .us = us,
                .pane = p.pane,
                .op = @enumFromInt(p.op),
                .phase = @enumFromInt(p.phase),
            };
            n += 1;
        }
        return out[0..n];
    }
};

/// A call this long is a stall. A healthy frame's calls take a few ms, and a
/// present waits at most 100 ms or so for its chain.
pub const stall_us: i64 = 250 * std.time.us_per_ms;

pub const Span = struct {
    pane: u32,
    op: Op,
    began_us: i64,
    took_us: i64,
    /// It had not returned when the report was made.
    open: bool,

    fn endUs(self: Span) i64 {
        return self.began_us +| self.took_us;
    }
};

/// The stalled call that begins at `marks[i]`, if one does.
fn stallAt(marks: []const Mark, i: usize, now_us: i64) ?Span {
    const m = marks[i];
    if (m.phase != .begin) return null;
    const ended: ?Mark = for (marks[i + 1 ..]) |later| {
        if (later.pane == m.pane and later.op == m.op) break later;
    } else null;
    // A second begin with no end between: the first one left early (a failed
    // draw). How long it took is not known, so it is not a stall.
    if (ended) |e| if (e.phase == .begin) return null;
    const took = (if (ended) |e| e.us else now_us) -| m.us;
    if (took < stall_us) return null;
    return .{ .pane = m.pane, .op = m.op, .began_us = m.us, .took_us = took, .open = ended == null };
}

/// The calls in `marks` (oldest first) that were stalled by the hang this loss
/// ended, in the order they began. At most `out.len`: the earliest are the
/// ones that matter.
///
/// That hang is the stall that ended last, and the stalls overlapping it. One
/// that was over before it began is some other slow moment: making the first
/// GL context of a process takes 400 ms on a busy machine.
pub fn stalls(marks: []const Mark, now_us: i64, out: []Span) []Span {
    var hang: ?Span = null;
    for (0..marks.len) |i| if (stallAt(marks, i, now_us)) |s| {
        if (hang == null or s.endUs() >= hang.?.endUs()) hang = s;
    };
    const h = hang orelse return out[0..0];
    if (now_us -| h.endUs() > hang_recent_us) return out[0..0];

    var n: usize = 0;
    for (0..marks.len) |i| {
        if (n == out.len) break;
        const s = stallAt(marks, i, now_us) orelse continue;
        if (s.endUs() < h.began_us) continue;
        out[n] = s;
        n += 1;
    }
    return out[0..n];
}

/// A stall that ended longer ago than this did not end in this loss. Not
/// shorter: a pane asks for the reset status only after a frame it presents,
/// so one whose hung frame was dropped (the window was resized under it)
/// notices at its next frame, which on a busy machine is seconds away.
pub const hang_recent_us: i64 = 10 * std.time.us_per_s;

/// The marks worth printing: the last `max` up to and including the beginning
/// of the first stall, or up to the end when nothing stalled. After that
/// moment the other panes only queue up behind the hang.
pub fn leadUp(marks: []const Mark, first: ?Span, max: usize) []const Mark {
    var stop = marks.len;
    if (first) |f| for (marks, 0..) |m, i| {
        if (m.us == f.began_us and m.pane == f.pane and m.op == f.op and m.phase == .begin) {
            stop = i + 1;
            break;
        }
    };
    return marks[stop -| max..stop];
}

/// One report per episode: every pane reports the same reset, within moments.
pub const report_gap_us: i64 = 10 * std.time.us_per_s;

pub fn reportDue(last_us: ?i64, now_us: i64) bool {
    const last = last_us orelse return true;
    return now_us -| last >= report_gap_us;
}

// -------------------------------------------------------------------------
// The process's recorder.
// -------------------------------------------------------------------------

var ring: Ring = .{};

var report_lock: std.Thread.Mutex = .{};
var last_report_us: ?i64 = null;
/// Guarded by `report_lock`; too big for a render thread's stack.
var report_marks: [Ring.capacity]Mark = undefined;

/// How a pane is named in the trace: its window handle, the same number the
/// app log's `hwnd=` and `pane=` carry.
pub fn paneId(hwnd: ?*anyopaque) u32 {
    return @truncate(@intFromPtr(hwnd));
}

pub fn begin(pane: u32, op: Op) void {
    ring.add(.{ .us = std.time.microTimestamp(), .pane = pane, .op = op, .phase = .begin });
}

pub fn end(pane: u32, op: Op) void {
    ring.add(.{ .us = std.time.microTimestamp(), .pane = pane, .op = op, .phase = .end });
}

/// The marks a frame stage (`OpenGL.traceStage`) stands for.
pub fn stage(pane: u32, comptime what: []const u8) void {
    const eql = comptime struct {
        fn f(name: []const u8) bool {
            return std.mem.eql(u8, what, name);
        }
    }.f;
    if (comptime eql("target-ready")) begin(pane, .draw);
    if (comptime eql("finish-begin")) {
        end(pane, .draw);
        begin(pane, .finish);
    }
    if (comptime eql("finish-end")) end(pane, .finish);
    if (comptime eql("comp-begin")) begin(pane, .lock);
    if (comptime eql("comp-begun")) end(pane, .lock);
    if (comptime eql("swap-begin")) begin(pane, .present);
}

/// Write what led up to a lost device. `pane` is the one that noticed first,
/// which is not always the one that caused it.
pub fn report(pane: u32, why: []const u8) void {
    report_lock.lock();
    defer report_lock.unlock();
    const now = std.time.microTimestamp();
    if (!reportDue(last_report_us, now)) return;
    last_report_us = now;

    const marks = ring.snapshot(&report_marks);
    var buf: [8]Span = undefined;
    const stalled = stalls(marks, now, &buf);
    const first: ?Span = if (stalled.len > 0) stalled[0] else null;

    var at: [32]u8 = undefined;
    log.warn("gpu trace: device lost ({s}) noticed by pane={d} at {s} marks={d} stalled={d}", .{
        why, pane, utc(&at, now), marks.len, stalled.len,
    });
    if (first) |f| log.warn("gpu trace: first stall pane={d} op={s} began={s} ms={d}", .{
        f.pane, @tagName(f.op), utc(&at, f.began_us), @divTrunc(f.took_us, std.time.us_per_ms),
    });
    for (stalled) |s| log.warn("gpu trace: stalled pane={d} op={s} ms={d} returned={}", .{
        s.pane, @tagName(s.op), @divTrunc(s.took_us, std.time.us_per_ms), !s.open,
    });
    const origin = if (first) |f| f.began_us else now;
    for (leadUp(marks, first, 32)) |m| log.warn("gpu trace: {d}us pane={d} {s} {s}", .{
        m.us -| origin, m.pane, @tagName(m.op), @tagName(m.phase),
    });
}

/// `2026-12-30T18:04:39.391Z`, the clock the event log's XML view uses.
pub fn utc(buf: *[32]u8, us: i64) []const u8 {
    const ms: u64 = @intCast(@max(0, @divFloor(us, std.time.us_per_ms)));
    const secs: std.time.epoch.EpochSeconds = .{ .secs = ms / std.time.ms_per_s };
    const day = secs.getEpochDay().calculateYearDay();
    const month = day.calculateMonthDay();
    const t = secs.getDaySeconds();
    return std.fmt.bufPrint(buf, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}Z", .{
        day.year,               month.month.numeric(),  month.day_index + 1,
        t.getHoursIntoDay(),    t.getMinutesIntoHour(), t.getSecondsIntoMinute(),
        ms % std.time.ms_per_s,
    }) catch "?";
}

// -------------------------------------------------------------------------
// Tests. `test\win32\gl-device-lost.ps1` arm I checks the live report.
// -------------------------------------------------------------------------

fn mk(ms: i64, pane: u32, op: Op, phase: Phase) Mark {
    return .{ .us = ms * std.time.us_per_ms, .pane = pane, .op = op, .phase = phase };
}

test "ring: marks come back whole and oldest first, and wrap keeps the newest" {
    const testing = std.testing;
    const r = try testing.allocator.create(Ring);
    defer testing.allocator.destroy(r);
    r.* = .{};
    const out = try testing.allocator.create([Ring.capacity]Mark);
    defer testing.allocator.destroy(out);

    try testing.expectEqual(@as(usize, 0), r.snapshot(out).len);
    r.add(mk(5, 0xFFFF_FFFF, .compose, .end));
    const one = r.snapshot(out);
    try testing.expectEqual(@as(usize, 1), one.len);
    try testing.expectEqual(mk(5, 0xFFFF_FFFF, .compose, .end), one[0]);

    for (0..Ring.capacity + 10) |i| r.add(mk(@intCast(i), @intCast(i), .finish, .begin));
    const all = r.snapshot(out);
    try testing.expectEqual(@as(usize, Ring.capacity), all.len);
    try testing.expectEqual(@as(u32, 10), all[0].pane);
    try testing.expectEqual(@as(u32, Ring.capacity + 9), all[all.len - 1].pane);
}

test "ring: a snapshot beside writers never mixes two marks" {
    const testing = std.testing;
    const r = try testing.allocator.create(Ring);
    defer testing.allocator.destroy(r);
    r.* = .{};
    const out = try testing.allocator.create([Ring.capacity]Mark);
    defer testing.allocator.destroy(out);

    const Writer = struct {
        fn run(ring_: *Ring, id: u32) void {
            // The time carries the pane, so a mixed mark is detectable.
            for (0..20_000) |_| ring_.add(.{ .us = id, .pane = id, .op = .finish, .phase = .begin });
        }
    };
    var threads: [4]std.Thread = undefined;
    var spawned: usize = 0;
    defer for (threads[0..spawned]) |t| t.join();
    // thread-join-audit: the defer above joins every spawned thread on all exits
    for (0..threads.len) |i| {
        threads[i] = try std.Thread.spawn(.{}, Writer.run, .{ r, @as(u32, @intCast(i + 1)) });
        spawned = i + 1;
    }
    for (0..50) |_| for (r.snapshot(out)) |m| {
        try testing.expectEqual(@as(i64, m.pane), m.us);
    };
}

test "stalls: names the call that hung first, not the pane that noticed" {
    const testing = std.testing;
    // Pane 7's finish hangs. Panes 8 and 9 block behind it, and 9 is released
    // and reports first while 7 has still not returned.
    const marks = [_]Mark{
        mk(0, 8, .finish, .begin),
        mk(3, 8, .finish, .end),
        mk(10, 7, .draw, .begin),
        mk(11, 7, .draw, .end),
        mk(11, 7, .finish, .begin),
        mk(14, 8, .finish, .begin),
        mk(20, 9, .present, .begin),
        mk(2100, 9, .present, .end),
    };
    var buf: [8]Span = undefined;
    const s = stalls(&marks, 2101 * std.time.us_per_ms, &buf);
    try testing.expectEqual(@as(usize, 3), s.len);
    try testing.expectEqual(@as(u32, 7), s[0].pane);
    try testing.expectEqual(Op.finish, s[0].op);
    try testing.expect(s[0].open);
    try testing.expectEqual(@as(u32, 9), s[2].pane);
    try testing.expect(!s[2].open);

    const lead = leadUp(&marks, s[0], 3);
    try testing.expectEqual(@as(usize, 3), lead.len);
    try testing.expectEqual(marks[4], lead[2]);
    // Room for fewer than stalled: the earliest are kept.
    try testing.expectEqual(@as(u32, 7), stalls(&marks, 2101 * std.time.us_per_ms, buf[0..1])[0].pane);
}

test "stalls: ordinary frames, short waits and abandoned calls are not stalls" {
    const testing = std.testing;
    const marks = [_]Mark{
        // Drew, failed, and drew again a second later: no end to the first.
        mk(0, 1, .draw, .begin),
        mk(1000, 1, .draw, .begin),
        mk(1002, 1, .draw, .end),
        mk(1002, 1, .present, .begin),
        mk(1102, 1, .present, .end),
        // Still running, but only just begun.
        mk(1190, 2, .finish, .begin),
    };
    var buf: [8]Span = undefined;
    try testing.expectEqual(@as(usize, 0), stalls(&marks, 1200 * std.time.us_per_ms, &buf).len);
    try testing.expectEqual(@as(usize, 2), leadUp(&marks, null, 2).len);
    try testing.expectEqual(marks[5], leadUp(&marks, null, 2)[1]);
    try testing.expectEqual(@as(usize, 0), leadUp(&.{}, null, 32).len);
    // A clock set back mid-call is not a stall either.
    try testing.expectEqual(@as(usize, 0), stalls(&marks, 0, &buf).len);
}

test "stalls: a slow moment that was over before the hang is not part of it" {
    const testing = std.testing;
    // The shape the live harness met: a 444 ms context at startup, then a
    // pane's finish hanging for 1.2 s.
    const marks = [_]Mark{
        mk(0, 0, .context, .begin),
        mk(444, 0, .context, .end),
        mk(600, 7, .finish, .begin),
        mk(1800, 7, .finish, .end),
    };
    var buf: [8]Span = undefined;
    const s = stalls(&marks, 1801 * std.time.us_per_ms, &buf);
    try testing.expectEqual(@as(usize, 1), s.len);
    try testing.expectEqual(@as(u32, 7), s[0].pane);
    try testing.expectEqual(Op.finish, s[0].op);
    // And a loss long after the last stall had no hang of its own.
    try testing.expectEqual(@as(usize, 0), stalls(&marks, 12_000 * std.time.us_per_ms, &buf).len);
}

test "reportDue: one report per episode" {
    const testing = std.testing;
    try testing.expect(reportDue(null, 0));
    try testing.expect(!reportDue(100, 101));
    try testing.expect(!reportDue(100, 50));
    try testing.expect(reportDue(100, 100 + report_gap_us));
}

test "utc: the event log's clock" {
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("1970-01-01T00:00:00.000Z", utc(&buf, 0));
    try std.testing.expectEqualStrings("2026-12-30T18:04:39.391Z", utc(&buf, 1798653879391 * std.time.us_per_ms));
}
