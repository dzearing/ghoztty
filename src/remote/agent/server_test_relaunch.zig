const server = @import("server.zig");

const std = @import("std");
const thread_stack = @import("../../os/thread_stack.zig");
const builtin = @import("builtin");
const protocol = @import("../protocol.zig");
const session = @import("session.zig");
const metrics = @import("metrics.zig");
const proc = @import("proc.zig");
const viewer_grants_mod = @import("viewer_grants.zig");
const web_tunnel_mod = @import("web_tunnel.zig");
const descendants = @import("descendants.zig");
const proc_control = @import("proc_control.zig");
const relay_perf = @import("relay_perf.zig");
const server_io = @import("server_io.zig");
const server_open_attach = @import("server_open_attach.zig");
const server_session_verbs = @import("server_session_verbs.zig");
const server_roster = @import("server_roster.zig");
const server_relaunch = @import("server_relaunch.zig");
const server_pumps = @import("server_pumps.zig");
const server_viewer_proc = @import("server_viewer_proc.zig");
const harness = @import("server_test_harness.zig");

const FakeChild = server.FakeChild;
const FakeSpawner = server.FakeSpawner;
const Harness = server.Harness;
const TestClock = server.TestClock;
const doOpen = server.doOpen;
const testing = server.testing;

test "RELAUNCH: ATTACH to a materialized session is dead+relaunchable; RELAUNCH revives it" {
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 100 };
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids, .tty = "/dev/ttys099" };
    var prng = std.Random.DefaultPrng.init(0xB0B);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    // Materialize a dead, relaunchable session directly in the store (simulating a
    // load-at-start from sessions.json). Recorded id is fixed so we can target it.
    const rec_id = "abcabcabcabcabcabcabcabcabcabcab";
    h.server.store.mutex.lock();
    _ = (h.server.store.table.materialize(.{
        .id = rec_id,
        .argv = "sleep 600",
        .fg_cmd = "claude --continue",
        .pinned = true,
        .created_ms = 50,
    }, 4096, h.clock.ms) catch unreachable).?;
    h.server.store.mutex.unlock();

    // ATTACH → dead + relaunchable (no exit_code); reply rides the session channel.
    try h.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
        .session_id = rec_id,
        .rows = 40,
        .cols = 120,
    });
    const af = try h.client.waitControl(.attached);
    var ap = try protocol.parseJson(protocol.Attached, alloc, af.payload);
    defer ap.deinit();
    try testing.expectEqual(protocol.Attached.AttachStatus.dead, ap.value.status);
    try testing.expect(ap.value.relaunchable);
    try testing.expect(ap.value.exit_code == null);
    // The dead reply names BOTH labels (T230/T429): the recorded relaunch argv
    // and the sampled foreground command the notice prefers.
    try testing.expectEqualStrings("sleep 600", ap.value.argv.?);
    try testing.expectEqualStrings("claude --continue", ap.value.foreground_cmd.?);
    const channel = af.channel; // the session's data channel

    // RELAUNCH → the agent spawns the child, revives the session, and replies ok.
    // The viewer sends its live env/TERM (respawn fidelity, wp3): the agent must
    // apply them to the synthesized OPEN so the respawned shell keeps its
    // GHOZTTY_PANE_ID & co. and TERM.
    const relaunch_env = [_]protocol.Open.EnvPair{
        .{ .key = "GHOZTTY_PANE_ID", .value = "0BAD-CAFE" },
    };
    try h.client.sendControlJson(.relaunch, protocol.control_channel, protocol.Relaunch{
        .session_id = rec_id,
        .rows = 40,
        .cols = 120,
        .env = &relaunch_env,
        .term = "xterm-256color",
    });
    const rf = try h.client.waitControl(.relaunched);
    try testing.expectEqual(channel, rf.channel);
    var rp = try protocol.parseJson(protocol.Relaunched, alloc, rf.payload);
    defer rp.deinit();
    try testing.expect(rp.value.ok and rp.value.found);
    try testing.expect(rp.value.pid != 0);
    // The fresh spawn's tty rides RELAUNCHED (wp3).
    try testing.expectEqualStrings("/dev/ttys099", rp.value.tty.?);
    // The respawn's OPEN carried the viewer-sent env + TERM (wp3 fidelity).
    try testing.expectEqual(@as(usize, 1), sp.last_env_count);
    try testing.expectEqualStrings("GHOZTTY_PANE_ID", sp.lastEnvKey());
    try testing.expectEqualStrings("0BAD-CAFE", sp.lastEnvValue());
    try testing.expectEqualStrings("xterm-256color", sp.lastTerm());

    // The session is now alive + not relaunchable, and streams fresh output.
    // The sampled foreground command was CLEARED (T429): it described the old
    // child's world, and the respawn starts at a fresh prompt.
    // Read under the lock, assert after it (T436): a `try` that returns while
    // holding `store.mutex` re-enters it in the test's own `defer h.deinit()`
    // and the failure reports as a deadlock in `shutdown` instead of as itself.
    h.server.store.mutex.lock();
    const s = h.server.store.table.getByChannel(channel).?;
    const alive = s.alive;
    const relaunchable = s.relaunchable;
    const fg_cmd_cleared = s.fg_cmd == null;
    // ...and the pane the viewer respawned it into was RECORDED (T552). This
    // record was materialized from a `sessions.json` with no pane id in it — the
    // shape an agent too old to persist the field leaves behind — so the
    // RELAUNCH env is the only place the answer could have come from.
    const pane_id = if (s.pane_id) |p| alloc.dupe(u8, p) catch null else null;
    defer if (pane_id) |p| alloc.free(p);
    h.server.store.mutex.unlock();
    try testing.expect(alive and !relaunchable);
    try testing.expect(fg_cmd_cleared);
    try testing.expectEqualStrings("0BAD-CAFE", pane_id.?);

    h.server.onChildOutput(channel, "back!");
    const d = try h.client.nextData();
    const dp = try protocol.DataPayload.decode(d.?.payload);
    try testing.expectEqual(@as(u64, 0), dp.byte_offset); // fresh stream from 0
    try testing.expectEqualSlices(u8, "back!", dp.bytes);
}

test "RELAUNCH: reboot ring snapshot is replayed (scrollback + divider) before live output" {
    const ring_snapshot = @import("ring_snapshot.zig");
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 100 };
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(0xD1CE);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 1 << 16, prng.random());

    // Point the store's reboot-floor state at a temp dir and seed BOTH files a real
    // agent restart would find: sessions.json (the roster) + rings/<id>.ring (the
    // pre-restart scrollback snapshot). Then loadPersisted materializes the session
    // AND preloads its ring — exactly the reboot path.
    var tmp = testing.tmpDir(.{});
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    const meta = try std.fs.path.join(alloc, &.{ dir_path, "sessions.json" });
    const rings = try std.fs.path.join(alloc, &.{ dir_path, "rings" });
    h.store.meta_path = meta;
    h.store.rings_dir = rings;
    // Ordered teardown (one defer, not several). The store only BORROWS
    // meta_path/rings_dir, and the server's reader threads touch them AFTER acking a
    // frame: handleRelaunch sends .relaunched and THEN calls persistMeta on the control
    // thread, and shutdown() calls snapshotRings. h.deinit() is what joins those
    // threads, so the borrowed paths and the temp dir must outlive it. Splitting these
    // into separate `defer`s frees the paths (LIFO) BEFORE h.deinit() joins the
    // threads, so a still-running persistMeta/snapshotRings writes through the freed
    // slices into the deleted dir — a use-after-free that surfaces as a garbage path
    // and a spurious EILSEQ/Unexpected snapshot-write warning. Deinit-then-free here
    // guarantees the writers are quiesced first.
    defer {
        h.deinit();
        alloc.free(rings);
        alloc.free(meta);
        alloc.free(dir_path);
        tmp.cleanup();
    }

    const rec_id = "abcabcabcabcabcabcabcabcabcabcab";
    // A raw ring the way a dead TUI leaves it: content interleaved with modes and
    // queries the restored pane must never see (they would re-arm mouse tracking
    // and answer into the fresh shell's stdin).
    const scrollback = "\x1b[?1003h\x1b[>1uPANE=3 PID=4242\r\ntick-3-0\r\n\x1b[ctick-3-1\r\n";
    {
        const recs = [_]@import("session_meta.zig").Record{.{ .id = rec_id, .argv = "sleep 600", .pinned = true, .created_ms = 50 }};
        const body = try @import("session_meta.zig").serialize(alloc, &recs);
        defer alloc.free(body);
        try @import("session_meta.zig").writeAtomic(alloc, meta, body);
        const rp = try ring_snapshot.pathFor(alloc, rings, rec_id);
        defer alloc.free(rp);
        try ring_snapshot.writeAtomic(alloc, rp, 0, 80, 24, scrollback);
    }
    try testing.expectEqual(@as(usize, 1), h.store.loadPersisted(1 << 16));

    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    // ATTACH → dead + relaunchable.
    try h.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
        .session_id = rec_id,
        .rows = 40,
        .cols = 120,
    });
    const af = try h.client.waitControl(.attached);
    const channel = af.channel;

    // RELAUNCH → reply carries replayed=true; the agent replays [scrollback][divider]
    // as one DATA frame at offset 0 BEFORE any live output.
    try h.client.sendControlJson(.relaunch, protocol.control_channel, protocol.Relaunch{
        .session_id = rec_id,
        .rows = 40,
        .cols = 120,
    });
    const rf = try h.client.waitControl(.relaunched);
    var rp = try protocol.parseJson(protocol.Relaunched, alloc, rf.payload);
    defer rp.deinit();
    try testing.expect(rp.value.ok and rp.value.found);
    try testing.expect(rp.value.replayed); // scrollback was replayed

    // First DATA frame: the replayed scrollback + divider at offset 0. The ring
    // is replayed as its HISTORY (content only), never raw.
    const d0 = (try h.client.nextData()).?;
    const dp0 = try protocol.DataPayload.decode(d0.payload);
    try testing.expectEqual(@as(u64, 0), dp0.byte_offset);
    const history = try @import("grid_snapshot.zig").historyFromRaw(alloc, scrollback, 80, 24);
    defer alloc.free(history);
    const want = try std.mem.concat(alloc, u8, &.{ history, session.reboot_divider });
    defer alloc.free(want);
    try testing.expectEqualSlices(u8, want, dp0.bytes);
    try testing.expect(std.mem.startsWith(u8, dp0.bytes, "PANE=3 PID=4242\r\ntick-3-0\r\ntick-3-1"));
    try testing.expect(std.mem.indexOf(u8, dp0.bytes, "\x1b[?1003h") == null);
    try testing.expect(std.mem.indexOf(u8, dp0.bytes, "\x1b[c") == null);
    try testing.expect(std.mem.indexOf(u8, dp0.bytes, "\x1b[>1u") == null);

    // Live output continues immediately AFTER the replayed content (no offset hole).
    h.server.onChildOutput(channel, "fresh-prompt$ ");
    const d1 = (try h.client.nextData()).?;
    const dp1 = try protocol.DataPayload.decode(d1.payload);
    try testing.expectEqual(@as(u64, want.len), dp1.byte_offset);
    try testing.expectEqualSlices(u8, "fresh-prompt$ ", dp1.bytes);
}

test "T824 RELAUNCH: the viewer's notice is spliced into the tail of the replay" {
    // The raw reboot-scrollback replay re-arms every mode the DEAD program
    // enabled — mouse tracking above all — in a pane that program no longer
    // controls, so hovering types `35;1;12M` into the respawned shell. The undo
    // has to be ORDERED between the replay and the respawned child's first byte:
    // a viewer that injects it locally races the child, and under `rerun` can
    // switch off the tracking the re-run TUI has just switched on. Only the
    // producer can order it, hence `Relaunch.notice`.
    const ring_snapshot = @import("ring_snapshot.zig");
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 100 };
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(0xC0DE5);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 1 << 16, prng.random());

    var tmp = testing.tmpDir(.{});
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    const meta = try std.fs.path.join(alloc, &.{ dir_path, "sessions.json" });
    const rings = try std.fs.path.join(alloc, &.{ dir_path, "rings" });
    h.store.meta_path = meta;
    h.store.rings_dir = rings;
    // Same deinit-then-free ordering as the sibling replay test above: the store
    // only BORROWS these paths and the reader threads touch them after acking a
    // frame.
    defer {
        h.deinit();
        alloc.free(rings);
        alloc.free(meta);
        alloc.free(dir_path);
        tmp.cleanup();
    }

    const rec_id = "cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd";
    const scrollback = "PANE=3 PID=4242\r\n\x1b[?1003h\x1b[?1006htick-3-0\r\n";
    {
        const recs = [_]@import("session_meta.zig").Record{.{ .id = rec_id, .argv = "htop", .pinned = true, .created_ms = 50 }};
        const body = try @import("session_meta.zig").serialize(alloc, &recs);
        defer alloc.free(body);
        try @import("session_meta.zig").writeAtomic(alloc, meta, body);
        const rp = try ring_snapshot.pathFor(alloc, rings, rec_id);
        defer alloc.free(rp);
        try ring_snapshot.writeAtomic(alloc, rp, 0, 80, 24, scrollback);
    }
    try testing.expectEqual(@as(usize, 1), h.store.loadPersisted(1 << 16));

    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    try h.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
        .session_id = rec_id,
        .rows = 24,
        .cols = 80,
    });
    const af = try h.client.waitControl(.attached);
    const channel = af.channel;

    const notice = "\x1b[?1003l\x1b[?1006l";
    try h.client.sendControlJson(.relaunch, protocol.control_channel, protocol.Relaunch{
        .session_id = rec_id,
        .rows = 24,
        .cols = 80,
        .notice = notice,
    });

    const d0 = (try h.client.nextData()).?;
    const dp0 = try protocol.DataPayload.decode(d0.payload);
    // Order is the whole point: restored scrollback, then the agent's divider,
    // then our reset — and the reset is the TAIL, so the respawned child's first
    // output continues after it instead of being undone by it.
    //
    // Since the T1796 merge (main 7e78aacf4) the restored scrollback of a
    // holderless reboot is the session's HISTORY, which never carries the dead
    // program's modes at all — the `?1003h` the raw ring held is gone before
    // the reset even has to undo it. The order the reset exists for still holds.
    const idx_back = std.mem.indexOf(u8, dp0.bytes, "PANE=3 PID=4242").?;
    const idx_tick = std.mem.indexOf(u8, dp0.bytes, "tick-3-0").?;
    const idx_div = std.mem.indexOf(u8, dp0.bytes, session.reboot_divider).?;
    const idx_notice = std.mem.indexOf(u8, dp0.bytes, notice).?;
    try testing.expect(std.mem.indexOf(u8, dp0.bytes[0..idx_div], "\x1b[?1003h") == null);
    try testing.expect(idx_back < idx_tick);
    try testing.expect(idx_tick < idx_div);
    try testing.expect(idx_div < idx_notice);
    try testing.expectEqual(dp0.bytes.len, idx_notice + notice.len);

    const rf = try h.client.waitControl(.relaunched);
    var rp2 = try protocol.parseJson(protocol.Relaunched, alloc, rf.payload);
    defer rp2.deinit();
    try testing.expect(rp2.value.ok and rp2.value.found);
    // `replayed` still means "there was a real snapshot" — sampled BEFORE the
    // notice was appended — so a notice alone can never make the viewer suppress
    // its own divider.
    try testing.expect(rp2.value.replayed);

    // No offset hole: the child's first byte lands immediately after the notice,
    // so the reset can never be re-applied on top of the respawned program.
    h.server.onChildOutput(channel, "fresh-prompt$ ");
    const d1 = (try h.client.nextData()).?;
    const dp1 = try protocol.DataPayload.decode(d1.payload);
    try testing.expectEqual(@as(u64, dp0.bytes.len), dp1.byte_offset);
    try testing.expectEqualSlices(u8, "fresh-prompt$ ", dp1.bytes);
}

test "T824 RELAUNCH: a notice on an EMPTY ring does not read as replayed scrollback" {
    // `replayed` is what makes the viewer suppress its own "session restarted"
    // divider. Sampled after the notice append it would be true for a blank
    // relaunch too, and the pane would come back with no marker at all.
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 100 };
    var fc0: FakeChild = .{ .alloc = alloc };
    defer fc0.deinit();
    var fc1: FakeChild = .{ .alloc = alloc };
    defer fc1.deinit();
    var kids = [_]*FakeChild{ &fc0, &fc1 };
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(0xBEEF5);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    try h.client.sendControlJson(.open, protocol.control_channel, protocol.Open{
        .command = "sleep 600",
        .rows = 24,
        .cols = 80,
    });
    const of = try h.client.waitControl(.opened);
    var op = try protocol.parseJson(protocol.Opened, alloc, of.payload);
    defer op.deinit();

    // A reboot-materialized tombstone in place, with nothing in its ring.
    h.server.store.mutex.lock();
    const s = h.server.store.table.getByIdStr(op.value.session_id).?;
    s.alive = false;
    s.relaunchable = true;
    const sid = s.id_str;
    h.server.store.mutex.unlock();

    try h.client.sendControlJson(.relaunch, protocol.control_channel, protocol.Relaunch{
        .session_id = &sid,
        .rows = 24,
        .cols = 80,
        .notice = "\x1b[?1003l",
    });
    const rf = try h.client.waitControl(.relaunched);
    var rp = try protocol.parseJson(protocol.Relaunched, alloc, rf.payload);
    defer rp.deinit();
    try testing.expect(rp.value.ok and rp.value.found);
    try testing.expect(!rp.value.replayed);
    try testing.expectEqual(@as(u16, 0), rp.value.replay_cols);
    try testing.expectEqual(@as(u16, 0), rp.value.replay_rows);
}

test "T1264 RELAUNCH: a tombstone the running agent never reloaded still gets ONE divider" {
    // The reboot path preloads [scrollback][divider] from disk. A session whose
    // shell died under a STILL-RUNNING agent has scrollback in its live ring and
    // never went near that path — but `replayed` is true for it all the same, so
    // the viewer suppresses its own divider and the restart used to be invisible.
    // The agent places it, because only the producer can place it between the old
    // output and the respawned child's first byte.
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 100 };
    var fc0: FakeChild = .{ .alloc = alloc };
    defer fc0.deinit();
    var fc1: FakeChild = .{ .alloc = alloc };
    defer fc1.deinit();
    var kids = [_]*FakeChild{ &fc0, &fc1 };
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(0x1264);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    try h.client.sendControlJson(.open, protocol.control_channel, protocol.Open{
        .command = "sleep 600",
        .rows = 24,
        .cols = 80,
    });
    const of = try h.client.waitControl(.opened);
    var op = try protocol.parseJson(protocol.Opened, alloc, of.payload);
    defer op.deinit();

    // Live output lands in the ring, and reaches the attached viewer as it happens.
    const before = "tick-0\r\ntick-1\r\n";
    h.server.onChildOutput(of.channel, before);
    const d_live = (try h.client.nextData()).?;
    const dp_live = try protocol.DataPayload.decode(d_live.payload);
    try testing.expectEqualSlices(u8, before, dp_live.bytes);

    // The shell dies: a tombstone with a NON-empty ring and no disk snapshot.
    h.server.store.mutex.lock();
    const s = h.server.store.table.getByIdStr(op.value.session_id).?;
    s.alive = false;
    s.relaunchable = true;
    const sid = s.id_str;
    h.server.store.mutex.unlock();

    try h.client.sendControlJson(.relaunch, protocol.control_channel, protocol.Relaunch{
        .session_id = &sid,
        .rows = 24,
        .cols = 80,
    });
    const rf = try h.client.waitControl(.relaunched);
    var rp = try protocol.parseJson(protocol.Relaunched, alloc, rf.payload);
    defer rp.deinit();
    try testing.expect(rp.value.ok and rp.value.found);
    // Scrollback was replayed, so the viewer prints nothing of its own...
    try testing.expect(rp.value.replayed);

    // ...and what it replays ENDS with the divider, exactly once, with the
    // pre-kill output above it rather than below.
    const d0 = (try h.client.nextData()).?;
    const dp0 = try protocol.DataPayload.decode(d0.payload);
    try testing.expectEqual(@as(u64, 0), dp0.byte_offset);
    const want = before ++ session.reboot_divider;
    try testing.expectEqualSlices(u8, want, dp0.bytes);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, dp0.bytes, session.reboot_divider));

    // The respawned child's first output continues after it — no offset hole, and
    // nothing of the fresh shell lands above the marker.
    h.server.onChildOutput(of.channel, "fresh-prompt$ ");
    const d1 = (try h.client.nextData()).?;
    const dp1 = try protocol.DataPayload.decode(d1.payload);
    try testing.expectEqual(@as(u64, want.len), dp1.byte_offset);
    try testing.expectEqualSlices(u8, "fresh-prompt$ ", dp1.bytes);
}

test "T1793 a watching viewer is told its holder died, and respawns a fresh shell in place with no replay" {
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 100 };
    var fc0: FakeChild = .{ .alloc = alloc };
    defer fc0.deinit();
    var fc1: FakeChild = .{ .alloc = alloc };
    defer fc1.deinit();
    var kids = [_]*FakeChild{ &fc0, &fc1 };
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(0x1793);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    const caps = [_][]const u8{ protocol.capability.close_session, protocol.capability.holder_lost };
    try h.client.handshakeCaps(&caps);
    _ = try h.server.waitHandshake();

    // A pane opened WITH a command — the case where re-running the recording
    // would be wrong.
    // Copied out by `doOpen`: a parsed payload aliases the mock client's
    // control buffer, which the EXIT below overwrites.
    const of = try doOpen(&h, .{ .command = "claude", .rows = 24, .cols = 80 });

    const before = "the conversation so far\r\n";
    h.server.onChildOutput(of.channel, before);
    _ = (try h.client.nextData()).?;

    // The holder dies under the watching pane.
    fc0.mutex.lock();
    fc0.exit_code = 1;
    fc0.fake_lost = true;
    fc0.mutex.unlock();
    h.server.onChildOutput(of.channel, "");

    const ef = try h.client.waitControl(.exit);
    var ep = try protocol.parseJson(protocol.Exit, alloc, ef.payload);
    defer ep.deinit();
    try testing.expect(ep.value.lost);
    try testing.expectEqualStrings("claude", ep.value.command.?);

    // The viewer respawns in place: a fresh shell, replaying from where it stands.
    try h.client.sendControlJson(.relaunch, protocol.control_channel, protocol.Relaunch{
        .session_id = &of.id,
        .rows = 24,
        .cols = 80,
        .fresh_shell = true,
        .replay_from = before.len,
    });
    const rf = try h.client.waitControl(.relaunched);
    var rp = try protocol.parseJson(protocol.Relaunched, alloc, rf.payload);
    defer rp.deinit();
    try testing.expect(rp.value.ok and rp.value.found);
    try testing.expect(!rp.value.replayed);
    // A fresh shell — the recorded command was NOT re-run...
    try testing.expect(sp.lastCommand() == null);
    // ...and the record no longer names it.
    h.server.store.mutex.lock();
    const argv_after = h.server.store.table.getByIdStr(&of.id).?.argv;
    h.server.store.mutex.unlock();
    try testing.expect(argv_after == null);

    // Nothing the pane already shows arrives twice: the fresh shell's first
    // byte is the next DATA, continuing the stream with no hole.
    h.server.onChildOutput(of.channel, "fresh-prompt> ");
    const d1 = (try h.client.nextData()).?;
    const dp1 = try protocol.DataPayload.decode(d1.payload);
    try testing.expectEqual(@as(u64, before.len), dp1.byte_offset);
    try testing.expectEqualSlices(u8, "fresh-prompt> ", dp1.bytes);
}

test "T1793 a viewer that did not negotiate holder_lost still gets the plain exit" {
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 100 };
    var fc0: FakeChild = .{ .alloc = alloc };
    defer fc0.deinit();
    var kids = [_]*FakeChild{&fc0};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(0x1794);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    // Copied out by `doOpen`: a parsed payload aliases the mock client's
    // control buffer, which the EXIT below overwrites.
    const of = try doOpen(&h, .{ .command = "claude", .rows = 24, .cols = 80 });

    fc0.mutex.lock();
    fc0.exit_code = 1;
    fc0.fake_lost = true;
    fc0.mutex.unlock();
    h.server.onChildOutput(of.channel, "");

    const ef = try h.client.waitControl(.exit);
    var ep = try protocol.parseJson(protocol.Exit, alloc, ef.payload);
    defer ep.deinit();
    try testing.expect(!ep.value.lost);
    try testing.expectEqual(@as(i64, 1), ep.value.code);
    h.server.store.mutex.lock();
    const s = h.server.store.table.getByIdStr(&of.id).?;
    const relaunchable = s.relaunchable;
    h.server.store.mutex.unlock();
    try testing.expect(!relaunchable);
}

test "OPEN records cwd → sessions.json carries it (T132 reboot floor)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 100 };
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(0x132);

    // The store only BORROWS `meta_path`, and the server's threads can write
    // through it until `h.deinit()` joins them — so the temp dir and the path
    // must be declared BEFORE the harness, making their (LIFO) cleanup run
    // AFTER it. The reverse order is a use-after-free, not a test-only nit.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    const meta_path = try std.fs.path.join(alloc, &.{ dir_path, "sessions.json" });
    defer alloc.free(meta_path);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    h.store.meta_path = meta_path;

    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    // The exact shape the loop's relaunch script sends: run a command, in a
    // named directory, pinned (a persistent local pane).
    try h.client.sendControlJson(.open, protocol.control_channel, protocol.Open{
        .command = "claude --continue",
        .cwd = "/work/ghoztty",
        .rows = 24,
        .cols = 80,
        .pinned = true,
    });
    const of = try h.client.waitControl(.opened);
    var op = try protocol.parseJson(protocol.Opened, alloc, of.payload);
    defer op.deinit();

    // The spawn itself got the directory (it always did) ...
    try testing.expectEqualStrings("/work/ghoztty", sp.lastCwd().?);

    // ... and so does the session, so the reboot floor on disk can relaunch
    // there. Before T132 `cwd` was dropped here and the record had none.
    h.store.mutex.lock();
    const s = h.store.table.getByIdStr(op.value.session_id).?;
    const s_cwd = s.cwd;
    h.store.mutex.unlock();
    try testing.expectEqualStrings("/work/ghoztty", s_cwd.?);

    // `handleOpen` persists on its own thread right after OPENED; persist here
    // so the read below is ordered rather than racing that write.
    h.store.persistMeta();

    const session_meta = @import("session_meta.zig");
    var parsed = (try session_meta.load(alloc, meta_path)).?;
    defer parsed.deinit();
    try testing.expectEqual(@as(usize, 1), parsed.value.sessions.len);
    try testing.expectEqualStrings("/work/ghoztty", parsed.value.sessions[0].cwd.?);
    try testing.expectEqualStrings("claude --continue", parsed.value.sessions[0].argv.?);
}

test "RELAUNCH respawns in the RECORDED cwd, not the agent's (T132)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 100 };
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(0x133);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    // A tombstone materialized from sessions.json after an agent restart —
    // the state the loop's panes were in when the upgrade script replaced the
    // agent binary.
    const rec_id = "dededededededededededededededede";
    h.server.store.mutex.lock();
    _ = (h.server.store.table.materialize(.{
        .id = rec_id,
        .argv = "claude --continue",
        .cwd = "/work/ghoztty",
        .pinned = true,
        .created_ms = 50,
    }, 4096, h.clock.ms) catch unreachable).?;
    h.server.store.mutex.unlock();

    try h.client.sendControlJson(.relaunch, protocol.control_channel, protocol.Relaunch{
        .session_id = rec_id,
        .rows = 24,
        .cols = 80,
    });
    const rf = try h.client.waitControl(.relaunched);
    var rp = try protocol.parseJson(protocol.Relaunched, alloc, rf.payload);
    defer rp.deinit();
    try testing.expect(rp.value.ok and rp.value.found);

    // The respawn ran in the recorded directory. With no recorded cwd this is
    // null and the child inherits the AGENT's cwd — on the win32 auto-launch
    // path, the launching script's (`C:\Windows\System32`).
    try testing.expectEqualStrings("/work/ghoztty", sp.lastCwd().?);
}

test "RELAUNCH: unknown session id → not found (client falls back to OPEN)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(0xF00D);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    try h.client.sendControlJson(.relaunch, protocol.control_channel, protocol.Relaunch{
        .session_id = "ffffffffffffffffffffffffffffffff",
        .rows = 24,
        .cols = 80,
    });
    const rf = try h.client.waitControl(.relaunched);
    var rp = try protocol.parseJson(protocol.Relaunched, alloc, rf.payload);
    defer rp.deinit();
    try testing.expect(!rp.value.ok and !rp.value.found);
}
