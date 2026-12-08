//! T339: the cross-machine "Restore All" (T336) with its NETWORK off the GUI
//! thread.
//!
//! Rebuilding another machine's topology costs 1 + N relay dials — one for the
//! layout pull, then one per rebuilt window, because a win32 window OWNS its
//! transport and frees it on close (`Window.deinit`), so a shared connection
//! would die with the first window the user closed. That ownership rule is
//! T336's and stands; what was wrong is that all N+1 full WebSocket upgrades ran
//! on the GUI thread. On loopback that is milliseconds and invisible; against a
//! real rendezvous relay it is N+1 round trips with the message loop STOPPED —
//! a 6-window machine on a 300 ms link freezes the app for ~2 seconds with no
//! cursor, no paint and no way to cancel.
//!
//! So the work is split down the line that decides it:
//!
//!   worker thread   dial → GET_LAYOUTS → LIST_SESSIONS → one dial per window
//!   GUI thread      decide + `restoreWindow` per window (it creates windows)
//!
//! The pattern is the one `SessionRoster.fetch` (T295/T319) and
//! `RemoteReconnect`'s redial already use here: spawn, block off-thread,
//! `PostMessage` the result back to the app's message window (never to the
//! chooser's own — `DestroyWindow` discards a window's queued messages, and a
//! discarded reply would leak every connection it carries, the T318/T295
//! lesson).
//!
//! OWNERSHIP is the part worth stating. One `Job` allocation travels both ways:
//! the GUI thread fills in where to dial and what is already open, the worker
//! fills in what it pulled and dialed, and the GUI thread consumes it and frees
//! it. Every dial it carries is freed by `Job.destroy` unless the rebuild handed
//! it to a window first — so a reply landing after the chooser closed, after the
//! app started quitting, or on a window that failed to build cannot leak a
//! transport, and cannot hand one to a window that no longer exists.
//!
//! The per-window dials are CONCURRENT (T616). Off the GUI thread they stopped
//! blocking paint, which was T339's defect, but serially they still cost
//! `(1 + N) x RTT` before the first window appeared — the wait grew with the
//! number of windows the user was bringing back. They are independent by
//! construction (each window owns its transport for life), so they fan out
//! across a small pool and the whole restore costs about two round trips
//! whatever N is. The pool is BOUNDED because the far end is not ours: a
//! machine with 40 windows must not open 40 simultaneous WebSocket upgrades at
//! a relay that may rate-limit them.

const std = @import("std");
const thread_stack = @import("../../os/thread_stack.zig");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

const App = @import("App.zig");
const MachineConnectionPool = @import("MachineConnectionPool.zig");
const Window = @import("Window.zig");
const layout_blobs = @import("layout_blobs.zig");
const session_layout = @import("session_layout.zig");
const relay_dial = @import("../../remote/relay_dial.zig");
const relay_signout = @import("relay_signout.zig");
const dial_failure = @import("dial_failure.zig");
const w32 = @import("win32.zig");

const log = std.log.scoped(.win32);

/// Posted to the app's message window when a restore worker is done.
/// wparam = `*Job`, owned by the handler.
pub const WM_APP_RESTORE_ALL: u32 = w32.WM_APP + 19;

/// The relay credentials a restore dials with. BORROWED for the `start` call
/// (the chooser owns them, and it may close while the worker is still dialing);
/// `start` deep-copies them into the job.
pub const Target = struct {
    base: []const u8,
    device: []const u8,
    token: []const u8,
    /// Restrict the rebuild to the layout windows holding THESE session ids
    /// (T713's sign-in replay). Empty — the chooser's "Restore All" — means the
    /// whole machine, which is that button's entire promise. BORROWED like the
    /// rest of the target; `start` deep-copies.
    only: []const []const u8 = &.{},
    /// This restore is one leg of a sign-in replay (T3389): when it lands, the
    /// relay-window record replays whatever these layouts did not cover.
    signin: bool = false,
};

/// One window the worker prepared: its decoded layout plus the transport it
/// dialed for it. `dialed` is owned by the job until the GUI thread hands it to
/// a window, which nulls it — whatever is left is freed by `Job.destroy`.
pub const Prepared = struct {
    win: session_layout.Window,
    dialed: ?Window.RemoteDialed,
    /// Why this window's dial failed, when it did. Written by the one fan-out
    /// thread that owns this slot and read on the worker once they have all
    /// joined, so it needs no synchronisation of its own.
    ///
    /// It exists because a restore where EVERY window failed to dial used to be
    /// indistinguishable from one where the machine had nothing to give back:
    /// the pull had succeeded, so `job.err` was null, and the chooser said
    /// "Nothing to restore - these sessions are already open, or no layout was
    /// saved." to a user whose session had simply expired between the pull and
    /// the dials. A credential that rotates in that window is the ordinary way
    /// in, and since T810 — where the pull may ride a connection that was
    /// authenticated minutes ago — it is the ONLY thing that would notice.
    err: ?App.RestoreAllError = null,
};

/// The whole job, allocated on the GUI thread and freed there: the worker only
/// ever fills fields in. One allocation for both directions, so there is exactly
/// one free path for everything a restore holds.
pub const Job = struct {
    alloc: Allocator,
    /// The app's message window — the reply's destination.
    hwnd: w32.HWND,
    /// Which chooser asked, matched on the way back by ID and never by pointer.
    chooser_id: u64,

    // --- filled in by `start`, owned ------------------------------------
    base: []u8,
    device: []u8,
    token: []u8,
    /// Session ids one of OUR panes already holds on that machine, snapshotted
    /// on the GUI thread. The worker skips their windows rather than dialing a
    /// transport the double-attach guard is about to throw away.
    open: [][]u8 = &.{},
    /// T713: the sessions a sign-out suspended on this machine. Empty ⇒ no
    /// filter at all (the chooser's whole-machine Restore All).
    only: [][]u8 = &.{},
    /// `Target.signin` (T3389).
    signin: bool = false,
    /// The machine's POOLED connection, borrowed on the GUI thread by `start`
    /// when the pool already holds one warm (T810) — the worker then runs the
    /// pull over it instead of dialing a second socket to the same agent. Null
    /// when the pool has nothing for this endpoint, and the worker dials its own
    /// exactly as before. Carries a retain for the whole job, which is what lets
    /// a blocking RPC on the worker thread outlive the chooser's own lease;
    /// `destroy` gives it back.
    pull_entry: ?*MachineConnectionPool.Entry = null,

    // --- filled in by the worker ---------------------------------------
    /// Non-null ⇒ the pull never completed, so nothing was dialed and there is
    /// nothing to rebuild; the chooser turns it into a sentence.
    err: ?App.RestoreAllError = null,
    decoded: ?layout_blobs.Decoded = null,
    probe: App.AttachProbe = .{},
    prepared: []Prepared = &.{},
    /// How many layout blobs the machine holds, for the "nothing to rebuild"
    /// line — a machine with none is a different fact from one whose windows
    /// are all already open here.
    held: usize = 0,

    /// The machine every prepared window is dialed to, recorded on each rebuilt
    /// window so T68's "New Window" re-dials the same one. Borrows this job's
    /// strings; `setRemoteMachine` dupes them.
    pub fn machine(self: *const Job) Window.RemoteMachine {
        return .{ .relay = .{ .base = self.base, .device = self.device, .token = self.token } };
    }

    /// Whether one of our panes already holds a session this window wants, per
    /// the GUI-thread snapshot. One leaf is enough: a window is restored as a
    /// unit (`App.windowIsOpenOn` states the same rule against LIVE panes, which
    /// is what the GUI thread re-checks before it builds anything).
    fn windowIsOpen(self: *const Job, win: session_layout.Window) bool {
        for (win.tabs) |tab| {
            for (tab.nodes) |node| {
                const leaf = node.leaf orelse continue;
                const sid = leaf.session_id orelse continue;
                if (sid.len == 0) continue;
                for (self.open) |id| {
                    if (std.mem.eql(u8, id, sid)) return true;
                }
            }
        }
        return false;
    }

    /// Whether the sign-in replay wants this layout window (T713). With no
    /// filter every window is wanted — that is the chooser's Restore All. With
    /// one, a window is wanted only when it holds a session the sign-out let go
    /// of, so windows the user closed themselves before signing out stay closed.
    fn windowIsWanted(self: *const Job, win: session_layout.Window) bool {
        if (self.only.len == 0) return true;
        for (win.tabs) |tab| {
            for (tab.nodes) |node| {
                const leaf = node.leaf orelse continue;
                const sid = leaf.session_id orelse continue;
                if (relay_signout.restoresWindow(&.{sid}, self.only)) return true;
            }
        }
        return false;
    }

    pub fn destroy(self: *Job) void {
        const alloc = self.alloc;
        // The borrowed pull, if there was one. Giving the reference back HERE
        // rather than in the worker keeps the job's one-free-path rule: the
        // reference is held for exactly as long as the job exists, whichever way
        // the job ends. Releasing it may free the transport (when the chooser's
        // lease went away mid-restore), which is the refcount doing its job.
        if (self.pull_entry) |e| {
            self.pull_entry = null;
            e.release();
        }
        // Every dial the rebuild did NOT take ownership of. This is the line
        // that makes a reply landing on a closed chooser (or a quitting app)
        // safe rather than a leaked connection per window.
        for (self.prepared) |p| if (p.dialed) |d| d.deinitDestroy(alloc);
        if (self.prepared.len > 0) alloc.free(self.prepared);
        self.probe.deinit();
        if (self.decoded) |d| d.deinit();
        for (self.open) |id| alloc.free(id);
        if (self.open.len > 0) alloc.free(self.open);
        for (self.only) |id| alloc.free(id);
        if (self.only.len > 0) alloc.free(self.only);
        alloc.free(self.base);
        alloc.free(self.device);
        alloc.free(self.token);
        alloc.destroy(self);
    }
};

/// How many window dials a restore has in flight at once (T616). The dials are
/// independent, so the only reason for a ceiling is the far end: a relay that
/// rate-limits, or a machine holding dozens of windows.
const max_parallel_dials: usize = 8;

/// How many HELPER threads a fan-out over `n` windows wants. The dialing thread
/// is one of the pool itself, so one window needs no helper at all and the pool
/// never exceeds `max_parallel_dials`.
fn helperCount(n: usize) usize {
    if (n == 0) return 0;
    return @min(n, max_parallel_dials) - 1;
}

/// The fan-out: one job, one shared cursor. Every thread — the worker included —
/// takes the next index and dials into that slot, so a slot is written by
/// exactly one thread and nothing but the cursor needs synchronising.
const Fanout = struct {
    job: *Job,
    next: std.atomic.Value(usize) = .init(0),

    fn run(self: *Fanout) void {
        const job = self.job;
        while (true) {
            const i = self.next.fetchAdd(1, .monotonic);
            if (i >= job.prepared.len) return;
            const p = &job.prepared[i];
            p.dialed = dialRelay(job.alloc, job.base, job.device, job.token) catch |err| {
                // A dial that fails costs exactly its own window: the slot stays
                // null, `adoptRestoreAll` skips it, and its siblings rebuild.
                // The reason is kept so a restore where they ALL failed can say
                // which failure it was (see `Prepared.err`).
                log.warn("restore all: window '{s}' dial failed err={}", .{ p.win.id, err });
                p.err = err;
                continue;
            };
        }
    }
};

/// GUI thread: start a cross-machine Restore All. Returns false when nothing was
/// started (out of memory, no message window, no thread) — the caller then says
/// so instead of waiting for a reply that will never come.
pub fn start(app: *App, chooser_id: u64, target: Target) bool {
    if (comptime builtin.os.tag != .windows) return false;
    const alloc = app.core_app.alloc;
    const hwnd = app.msg_hwnd orelse return false;

    const job = alloc.create(Job) catch return false;
    const base = alloc.dupe(u8, target.base) catch {
        alloc.destroy(job);
        return false;
    };
    const device = alloc.dupe(u8, target.device) catch {
        alloc.free(base);
        alloc.destroy(job);
        return false;
    };
    const token = alloc.dupe(u8, target.token) catch {
        alloc.free(base);
        alloc.free(device);
        alloc.destroy(job);
        return false;
    };
    job.* = .{
        .alloc = alloc,
        .hwnd = hwnd,
        .chooser_id = chooser_id,
        .base = base,
        .device = device,
        .token = token,
        .signin = target.signin,
    };
    // Read the live panes HERE, where they may be read at all. A failed
    // snapshot is an empty one: the guard is re-applied on the GUI thread
    // before anything is built, so the worst case is a wasted dial.
    job.open = app.openSessionIdsOn(alloc, job.machine()) catch &.{};
    // T713's filter. A copy that fails leaves the filter EMPTY, which would
    // widen a sign-in replay into a whole-machine Restore All — so the job is
    // abandoned instead. Restoring nothing is recoverable (the chooser's own
    // button is right there); handing back windows the user closed is not.
    job.only = dupeIds(alloc, target.only) catch {
        job.destroy();
        return false;
    };
    // The machine's warm connection, if the pool has one — which it does for
    // the entry that presses this button, because the chooser holds a lease on
    // exactly the selected machine (T461). `borrow` is GUI-thread only, so it
    // happens HERE and the retain it returns is what carries the connection
    // across to the worker (T810). Null is the ordinary answer for the sign-in
    // replay, which runs with no chooser open; the worker then dials.
    job.pull_entry = app.machine_pool.borrow(.{
        .relay = .{ .base = job.base, .device = job.device },
    });

    const thread = std.Thread.spawn(thread_stack.config, worker, .{job}) catch |err| {
        log.warn("restore all: worker thread spawn failed err={}", .{err});
        job.destroy();
        return false;
    };
    thread.detach();
    return true;
}

/// Deep-copy a borrowed id list onto `alloc`, all or nothing.
fn dupeIds(alloc: Allocator, ids: []const []const u8) Allocator.Error![][]u8 {
    if (ids.len == 0) return &.{};
    var out: std.ArrayList([]u8) = .empty;
    errdefer {
        for (out.items) |s| alloc.free(s);
        out.deinit(alloc);
    }
    for (ids) |id| try out.append(alloc, try alloc.dupe(u8, id));
    return out.toOwnedSlice(alloc);
}

fn worker(job: *Job) void {
    const alloc = job.alloc;

    // The PULL's connection. The pool's warm one when `start` could borrow it
    // (T810) — the chooser that pressed the button is already holding that
    // machine's socket open, so dialing a second one here paid a whole TCP +
    // TLS + WebSocket upgrade + HELLO before the first window could appear, for
    // a link that was sitting right there. The LOCAL arm has always worked this
    // way (`RestoreAllLocal` takes the agent's shared connection), and this is
    // the same borrow for a remote machine.
    //
    // Otherwise a fresh one, short-lived by design, exactly like the roster's
    // browse dial and freed below whatever happens. Either way the windows never
    // ride it — each takes its own, because a win32 window OWNS its transport
    // and frees it on close (T336), which is why only the pull is poolable.
    var dialed_pull: ?Window.RemoteDialed = null;
    defer if (dialed_pull) |d| d.deinitDestroy(alloc);

    var pull_conn = if (job.pull_entry) |e| e.conn() else blk: {
        const d = dialRelay(alloc, job.base, job.device, job.token) catch |err| {
            job.err = err;
            return finish(job);
        };
        dialed_pull = d;
        break :blk d.conn();
    };

    const payload = pull_conn.requestLayouts(App.restore_probe_timeout_ns) catch |err| retry: {
        // A borrowed link can die between the GUI thread borrowing it and this
        // RPC reaching the agent — the pool drops a dead entry, but only once
        // the notification has been dispatched. Falling back to our own dial
        // costs one wasted timeout in a race that was already rare; NOT falling
        // back would tell the user their machine is unreachable while a fresh
        // dial would have reached it, which is the one outcome this borrow must
        // not be able to produce. A fresh pull that fails is reported as before.
        const e = job.pull_entry orelse {
            log.warn("restore all: GET_LAYOUTS failed err={}", .{err});
            job.err = error.PullFailed;
            return finish(job);
        };
        log.warn("restore all: GET_LAYOUTS over the pooled link failed err={}; dialing our own", .{err});
        job.pull_entry = null;
        e.release();

        const d = dialRelay(alloc, job.base, job.device, job.token) catch |derr| {
            job.err = derr;
            return finish(job);
        };
        dialed_pull = d;
        pull_conn = d.conn();
        break :retry pull_conn.requestLayouts(App.restore_probe_timeout_ns) catch |rerr| {
            log.warn("restore all: GET_LAYOUTS failed err={}", .{rerr});
            job.err = error.PullFailed;
            return finish(job);
        };
    };
    defer alloc.free(payload);

    const decoded = layout_blobs.decodeLayouts(alloc, payload) catch |err| {
        log.warn("restore all: layouts payload unreadable err={}", .{err});
        job.err = error.PullFailed;
        return finish(job);
    };
    job.decoded = decoded;
    job.held = decoded.windows.len;
    if (decoded.skipped > 0) {
        // Said out loud rather than silently: "3 of 5 windows" is a different
        // fact from "3 windows", and only one of them is worth investigating.
        log.warn("restore all: {d} blob(s) skipped as unreadable", .{decoded.skipped});
    }

    // `.attachable` on the CROSS-MACHINE arm (T851 keeps the local one). A
    // remote roster's attached flag can be our own dropped connection the far
    // agent has not reaped, so withholding on it would refuse to restore our
    // own sessions. A genuine second holder is NOT adjudicated on the wire —
    // the agent takes the newest attach and says nothing (T703) — so this arm
    // accepts the steal deliberately; T1506 tracks telling the loser.
    job.probe = App.AttachProbe.take(alloc, pull_conn, .attachable);
    const attach_ptr = job.probe.attachSet();

    var list: std.ArrayList(Prepared) = .empty;
    defer list.deinit(alloc);
    for (decoded.windows) |win| {
        if (!App.restoreWindowHasAttachableLeaf(win, attach_ptr)) continue;
        // T713: a sign-in replay rebuilds only what the sign-out took.
        if (!job.windowIsWanted(win)) {
            log.debug("restore all: '{s}' was not suspended by a sign-out, skipping", .{win.id});
            continue;
        }
        // The double-attach guard, applied against the GUI thread's snapshot so
        // a window that is already on screen costs no dial at all. The agent
        // rebinds a session to the NEWEST attach, so rebuilding a window whose
        // panes are already open would quietly steal them from the window that
        // has them — the user would watch their own terminal go blank to make a
        // copy of itself.
        if (job.windowIsOpen(win)) {
            log.info("restore all: '{s}' is already open here, skipping", .{win.id});
            continue;
        }

        // The slot only. Its transport is dialed below, with its siblings'
        // (T616) — but still BEFORE the rebuild, so a machine that stops
        // answering mid-restore costs a skipped window rather than a half-built
        // one.
        list.append(alloc, .{ .win = win, .dialed = null }) catch break;
    }
    // Nothing here owns a connection yet, so a failed hand-off is just an empty
    // restore rather than a slice of leaked transports.
    job.prepared = list.toOwnedSlice(alloc) catch &.{};

    dialAll(job);
    job.err = allDialsFailed(job.prepared);
    finish(job);
}

/// The failure to report when NOT ONE window could be dialed, or null whenever
/// at least one could (a partial restore is a restore — its siblings are on
/// screen and saying "failed" over them would be a lie).
///
/// The first recorded reason wins: they are all the same machine and the same
/// credential, so the dials fail for one reason, and picking a later one would
/// only change which of N identical errors the sentence came from.
fn allDialsFailed(prepared: []const Prepared) ?App.RestoreAllError {
    if (prepared.len == 0) return null;
    var first: ?App.RestoreAllError = null;
    for (prepared) |p| {
        if (p.dialed != null) return null;
        if (first == null) first = p.err;
    }
    return first;
}

/// Dial every prepared window's transport, at most `max_parallel_dials` at a
/// time, and return once they have all settled.
///
/// THIS thread is one of the pool, so a spawn that fails costs parallelism and
/// never a dial: with no helper at all this degrades exactly to the serial loop
/// it replaced. Every helper is joined before returning, which is what makes the
/// job safe to hand to the GUI thread the instant this returns.
fn dialAll(job: *Job) void {
    if (job.prepared.len == 0) return;

    var fan: Fanout = .{ .job = job };
    var threads: [max_parallel_dials - 1]std.Thread = undefined;
    var spawned: usize = 0;
    const helpers = helperCount(job.prepared.len);
    while (spawned < helpers) : (spawned += 1) {
        threads[spawned] = std.Thread.spawn(thread_stack.config, Fanout.run, .{&fan}) catch |err| {
            log.warn(
                "restore all: dial fan-out spawn failed err={}; dialing {d} at a time",
                .{ err, spawned + 1 },
            );
            break;
        };
    }
    fan.run();
    for (threads[0..spawned]) |t| t.join();
}

/// Hand the job back to the GUI thread, or free it when there is no longer a
/// GUI thread to hand it to.
fn finish(job: *Job) void {
    if (w32.PostMessageW(job.hwnd, WM_APP_RESTORE_ALL, @intFromPtr(job), 0) == 0) {
        // The app is going away; nothing will ever collect this.
        job.destroy();
    }
}

/// Dial an enrolled relay device, mapping the transport's errors onto the two
/// the chooser can actually say something useful about. Heap-owned so the result
/// can be handed to a window; the caller frees it if it does not.
///
/// Called from the WORKER thread only — it touches nothing but the allocator.
fn dialRelay(
    alloc: Allocator,
    base: []const u8,
    device: []const u8,
    token: []const u8,
) App.RestoreAllError!Window.RemoteDialed {
    const dialed = alloc.create(relay_dial.Dialed) catch return error.DialFailed;
    dialed.* = relay_dial.dial(alloc, base, device, token, .raw) catch |err| {
        log.warn(
            "restore all: relay dial failed relay={s} device={s} err={}",
            .{ base, device, err },
        );
        alloc.destroy(dialed);
        // A rejected bearer is not an unreachable machine, and telling the user
        // to check the network when the fix is signing in wastes their time
        // (the split T319 drew for the roster). A protocol skew is the third
        // sentence, drawn for the same reason (T628).
        return switch (dial_failure.classify(err)) {
            .unauthorized => error.Unauthorized,
            .incompatible => error.IncompatibleVersion,
            .unreachable_machine => error.DialFailed,
        };
    };
    return .{ .relay = dialed };
}

// =============================================================================
// Tests
// =============================================================================

const testing = std.testing;

/// A one-tab window whose single leaf carries `sid`.
fn oneLeafWindow(
    nodes: *[1]session_layout.Node,
    tabs: *[1]session_layout.Tab,
    sid: ?[]const u8,
) session_layout.Window {
    nodes[0] = .{ .leaf = .{ .session_id = sid } };
    tabs[0] = .{ .nodes = nodes[0..1] };
    return .{ .id = "w", .tabs = tabs[0..1] };
}

/// A job that carries nothing but the T713 filter — `windowIsWanted` reads no
/// other field, and the rest of a real job is a connection and a window handle.
fn filterJob(only: [][]u8) Job {
    return .{
        .alloc = testing.allocator,
        .hwnd = undefined,
        .chooser_id = 0,
        .base = undefined,
        .device = undefined,
        .token = undefined,
        .only = only,
    };
}

test "windowIsWanted: no filter is the chooser's whole-machine Restore All" {
    var nodes: [1]session_layout.Node = undefined;
    var tabs: [1]session_layout.Tab = undefined;
    const win = oneLeafWindow(&nodes, &tabs, "s1");

    const job = filterJob(&.{});
    try testing.expect(job.windowIsWanted(win));
    // Even a window whose leaf names no session at all.
    const anon = oneLeafWindow(&nodes, &tabs, null);
    try testing.expect(job.windowIsWanted(anon));
}

test "windowIsWanted: a sign-in replay takes only the suspended windows (T713)" {
    var nodes: [1]session_layout.Node = undefined;
    var tabs: [1]session_layout.Tab = undefined;

    var s1 = "s1".*;
    var only = [_][]u8{&s1};
    const job = filterJob(&only);

    try testing.expect(job.windowIsWanted(oneLeafWindow(&nodes, &tabs, "s1")));
    // A window the user had closed BEFORE signing out is not handed back.
    try testing.expect(!job.windowIsWanted(oneLeafWindow(&nodes, &tabs, "s9")));
    // Nor is one whose leaves name nothing we can match.
    try testing.expect(!job.windowIsWanted(oneLeafWindow(&nodes, &tabs, null)));
}

test "the dial fan-out counts the dialing thread as one of the pool" {
    // No windows, no threads; one window is dialed by the worker itself.
    try testing.expectEqual(@as(usize, 0), helperCount(0));
    try testing.expectEqual(@as(usize, 0), helperCount(1));
    // N windows below the ceiling all dial at once.
    try testing.expectEqual(@as(usize, 1), helperCount(2));
    try testing.expectEqual(@as(usize, max_parallel_dials - 1), helperCount(max_parallel_dials));
    // And above it the pool stops growing - a 40-window machine must not open
    // 40 simultaneous upgrades at a relay that may rate-limit them.
    try testing.expectEqual(@as(usize, max_parallel_dials - 1), helperCount(40));
    // The helper array is sized off the same ceiling, so this may never exceed it.
    try testing.expect(helperCount(1000) <= max_parallel_dials - 1);
}

test "windowIsOpen matches a snapshotted session id" {
    var nodes: [1]session_layout.Node = undefined;
    var tabs: [1]session_layout.Tab = undefined;

    var open = [_][]u8{
        @constCast("sess-a"[0..]),
        @constCast("sess-b"[0..]),
    };
    const job: Job = .{
        .alloc = testing.allocator,
        .hwnd = undefined,
        .chooser_id = 1,
        .base = @constCast("http://r"[0..]),
        .device = @constCast("dev"[0..]),
        .token = @constCast("tok"[0..]),
        .open = open[0..],
    };

    try testing.expect(job.windowIsOpen(oneLeafWindow(&nodes, &tabs, "sess-b")));
    try testing.expect(!job.windowIsOpen(oneLeafWindow(&nodes, &tabs, "sess-c")));
    // No id and an empty id are both "not open" — neither names a session.
    try testing.expect(!job.windowIsOpen(oneLeafWindow(&nodes, &tabs, null)));
    try testing.expect(!job.windowIsOpen(oneLeafWindow(&nodes, &tabs, "")));
}

test "windowIsOpen with an empty snapshot never matches" {
    var nodes: [1]session_layout.Node = undefined;
    var tabs: [1]session_layout.Tab = undefined;
    const job: Job = .{
        .alloc = testing.allocator,
        .hwnd = undefined,
        .chooser_id = 1,
        .base = @constCast("http://r"[0..]),
        .device = @constCast("dev"[0..]),
        .token = @constCast("tok"[0..]),
    };
    try testing.expect(!job.windowIsOpen(oneLeafWindow(&nodes, &tabs, "sess-a")));
}

test "a restore reports the dial failure only when NOT ONE window got through" {
    var nodes: [1]session_layout.Node = undefined;
    var tabs: [1]session_layout.Tab = undefined;
    const win = oneLeafWindow(&nodes, &tabs, "s1");

    // Nothing prepared is "nothing to restore", not a failure: the pull worked
    // and every window it held was filtered out.
    try testing.expectEqual(@as(?App.RestoreAllError, null), allDialsFailed(&.{}));

    // Every dial failed — the sentence the user is owed is the dials', because
    // it is the only thing that went wrong.
    const all_bad = [_]Prepared{
        .{ .win = win, .dialed = null, .err = error.Unauthorized },
        .{ .win = win, .dialed = null, .err = error.Unauthorized },
    };
    try testing.expectEqual(@as(?App.RestoreAllError, error.Unauthorized), allDialsFailed(&all_bad));

    // The first recorded reason wins, and a slot that failed before it could
    // classify anything does not erase one that did.
    const first_blank = [_]Prepared{
        .{ .win = win, .dialed = null, .err = null },
        .{ .win = win, .dialed = null, .err = error.IncompatibleVersion },
    };
    try testing.expectEqual(
        @as(?App.RestoreAllError, error.IncompatibleVersion),
        allDialsFailed(&first_blank),
    );

    // One window through is a RESTORE. Saying "failed" over windows that are on
    // screen would be a lie, so a partial restore reports nothing.
    const partial = [_]Prepared{
        .{ .win = win, .dialed = null, .err = error.DialFailed },
        .{ .win = win, .dialed = .{ .relay = undefined }, .err = null },
    };
    try testing.expectEqual(@as(?App.RestoreAllError, null), allDialsFailed(&partial));
}
