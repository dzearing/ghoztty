//! What a launch restore did with ONE terminal pane, and why (T4089).
//!
//! The restore's summary line ("attached 2 pane(s); 0 live agent session(s)
//! unattached") counts what DID attach. A pane whose session the agent no
//! longer has opens a fresh shell instead, and the summary is silent about it:
//! a pane that lost its session after an update and a pane that never had one
//! read the same. The user's report (2026-12-04) was exactly that shape - every
//! session came back after an update except the main Claude one - and the log
//! held nothing that said which pane, which session, or why.
//!
//! So restore logs one line per terminal pane, built from the verdict here:
//! the session id the pane recorded, what the agent's roster says about it
//! (alive and on a holder or not, a relaunchable tombstone, exited with a code,
//! or not listed at all), and what the pane does about it.
//!
//! Pure std, no OS imports: `App.logPaneRestoreVerdicts` is the mechanism; the
//! rule lives here so both test lanes cover it. Generic over the roster row so
//! this file needs nothing from the connection module; a row needs `id`,
//! `alive`, `relaunchable`, `exit_code`, `pid`, `attached` and `holder_backed`.

const std = @import("std");

pub const Kind = enum {
    /// The agent has it running: the pane re-attaches.
    attach_live,
    /// A tombstone the agent can bring back (a reboot or an agent restart
    /// lost the process): the pane re-attaches and the relaunch policy decides
    /// what runs (by default a fresh shell in the session's folder).
    attach_tombstone,
    /// Running, but another running Ghoztty is showing it: left there.
    held_elsewhere,
    /// Listed, ended, and not relaunchable: the pane opens a fresh shell.
    fresh_exited,
    /// Not in the agent's roster at all: the pane opens a fresh shell.
    fresh_absent,
    /// The roster never arrived: the pane tries to attach anyway.
    attempt_unknown,
};

pub const Verdict = struct {
    kind: Kind,
    /// From the roster row, when there was one.
    pid: i64 = 0,
    holder_backed: bool = false,
    exit_code: ?i64 = null,

    /// The plain-words half of the log line.
    pub fn describe(self: Verdict) []const u8 {
        return switch (self.kind) {
            .attach_live => "re-attaching to the live session",
            .attach_tombstone => "re-attaching to a relaunchable tombstone (the session's process is gone); the relaunch policy decides what runs",
            .held_elsewhere => "left with the running Ghoztty that is showing it",
            .fresh_exited => "opening a fresh shell: the session ended and cannot be relaunched",
            .fresh_absent => "opening a fresh shell: the agent does not list this session",
            .attempt_unknown => "attempting to attach: the agent's session list never arrived",
        };
    }

    /// True when the pane will NOT show the session it recorded.
    pub fn lost(self: Verdict) bool {
        return switch (self.kind) {
            .fresh_exited, .fresh_absent => true,
            else => false,
        };
    }
};

/// The verdict for a pane that recorded session `sid`. `roster` is null when
/// the liveness probe never landed; `attachable` is the restore's attach set
/// (null with an unknown roster), whose rule this mirrors rather than restates:
/// a session in it attaches, a live one outside it is held elsewhere.
pub fn verdict(
    comptime Row: type,
    sid: []const u8,
    roster: ?[]const Row,
    attachable: ?*const std.StringHashMap(void),
) Verdict {
    const rows = roster orelse return .{ .kind = .attempt_unknown };
    const row: Row = for (rows) |r| {
        if (std.mem.eql(u8, r.id, sid)) break r;
    } else return .{ .kind = .fresh_absent };

    const in_set = if (attachable) |a| a.contains(sid) else true;
    var v: Verdict = .{
        .kind = undefined,
        .pid = row.pid,
        .holder_backed = row.holder_backed,
        .exit_code = row.exit_code,
    };
    v.kind = if (row.alive)
        (if (in_set) .attach_live else .held_elsewhere)
    else if (row.relaunchable)
        .attach_tombstone
    else
        .fresh_exited;
    return v;
}

const TestRow = struct {
    id: []const u8,
    alive: bool = false,
    relaunchable: bool = false,
    exit_code: ?i64 = null,
    pid: i64 = 0,
    attached: bool = false,
    holder_backed: bool = false,
};

test "T4089 a pane's restore verdict names what the agent said about its session" {
    const rows = [_]TestRow{
        .{ .id = "live-holder", .alive = true, .pid = 41, .holder_backed = true },
        .{ .id = "live-inproc", .alive = true, .pid = 42 },
        .{ .id = "tomb", .relaunchable = true },
        .{ .id = "exited", .exit_code = 3 },
        .{ .id = "held", .alive = true, .attached = true, .pid = 44 },
    };
    var set = std.StringHashMap(void).init(std.testing.allocator);
    defer set.deinit();
    try set.put("live-holder", {});
    try set.put("live-inproc", {});
    try set.put("tomb", {});

    const live = verdict(TestRow, "live-holder", &rows, &set);
    try std.testing.expectEqual(Kind.attach_live, live.kind);
    try std.testing.expectEqual(@as(i64, 41), live.pid);
    try std.testing.expect(live.holder_backed);
    try std.testing.expect(!live.lost());

    // The in-process case (hypothesis (a) of T4089) is visible on the line.
    const inproc = verdict(TestRow, "live-inproc", &rows, &set);
    try std.testing.expectEqual(Kind.attach_live, inproc.kind);
    try std.testing.expect(!inproc.holder_backed);

    try std.testing.expectEqual(Kind.attach_tombstone, verdict(TestRow, "tomb", &rows, &set).kind);

    const ex = verdict(TestRow, "exited", &rows, &set);
    try std.testing.expectEqual(Kind.fresh_exited, ex.kind);
    try std.testing.expectEqual(@as(?i64, 3), ex.exit_code);
    try std.testing.expect(ex.lost());

    try std.testing.expectEqual(Kind.held_elsewhere, verdict(TestRow, "held", &rows, &set).kind);

    const gone = verdict(TestRow, "never-heard-of-it", &rows, &set);
    try std.testing.expectEqual(Kind.fresh_absent, gone.kind);
    try std.testing.expect(gone.lost());

    // No roster: unknown, never "gone".
    const unk = verdict(TestRow, "live-holder", null, null);
    try std.testing.expectEqual(Kind.attempt_unknown, unk.kind);
    try std.testing.expect(!unk.lost());
}

test "T4089 every verdict has its own sentence" {
    inline for (std.meta.fields(Kind)) |f| {
        const v: Verdict = .{ .kind = @enumFromInt(f.value) };
        try std.testing.expect(v.describe().len > 0);
    }
}
