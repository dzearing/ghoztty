//! connection.zig's attach, relaunch and late-reply tests (T4476): resumed
//! attach and its byte-accurate resync, the T532 resume-point clamp, fresh
//! attach replay, dead and relaunchable sessions (T12c, T12c2), ATTACH_FAILED
//! (T657), the T3254 late-reply tests with their LateReplyAgent and
//! LateReplyHarness, T4373, FLOW pause, close/detach, and shutdown releasing a
//! parked OPEN. Test-only: connection.zig pulls this file into its `test { }`
//! block, and the lifecycle harness it drives lives in
//! connection_test_harness.zig.

const connection = @import("connection.zig");

const std = @import("std");
const protocol = @import("protocol.zig");
const ring = @import("inbound_ring.zig");
const test_util = @import("test_util.zig");
const test_harness = @import("connection_test_harness.zig");

const Allocator = connection.Allocator;
const Connection = connection.Connection;
const testing = std.testing;

const all_encodings = test_harness.all_encodings;
const ByteFifo = test_harness.ByteFifo;
const Loopback = test_harness.Loopback;
const MockAgent = test_harness.MockAgent;
const LifecycleAgent = test_harness.LifecycleAgent;
const LifecycleHarness = test_harness.LifecycleHarness;
const HandshakeAgentCtx = test_harness.HandshakeAgentCtx;
const agentSendData = test_harness.agentSendData;
const agentSendRepaint = test_harness.agentSendRepaint;
const drainChannel = test_harness.drainChannel;
const spinUntil = test_harness.spinUntil;

test "attachChannel: resumed attach — byte-accurate resync discard anchored at last_byte_offset (§7.3)" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.attach_status = .alive;
    // The agent's head. It used to be 10 here, BEHIND the client's
    // last_byte_offset of 11 — a state the protocol cannot produce (both are
    // "next byte" indices in one space, so a client cannot have applied a byte
    // the agent never emitted) and one the T532 clamp now treats as the
    // stale-stream signal it is. Set it where a real resumed attach puts it:
    // at or above what the client has applied.
    a.snapshot_at_offset = 20;
    a.tty = "/dev/ttys020";
    try h.start();

    // The client already APPLIED absolute bytes [0,11) (last_byte_offset = 11 =
    // next byte it expects). Replayed/overlapping bytes below that watermark
    // must be dropped; everything from 11 on must land.
    var outcome = try h.conn.attachChannel("session-xyz", 24, 80, 11, false);
    defer outcome.deinit();
    try testing.expectEqual(protocol.Attached.AttachStatus.alive, outcome.status);
    try testing.expectEqual(@as(u64, 20), outcome.snapshot_at_offset);
    // Untouched by the clamp: this resume point is behind the head.
    try testing.expectEqual(@as(u64, 11), outcome.resume_offset);
    try testing.expect(!outcome.attached_elsewhere);
    const pane = outcome.pane orelse return error.NoPane;
    try testing.expectEqualStrings("/home/me", outcome.cwd.?);
    try testing.expectEqualStrings("remote", outcome.title.?);
    // pid/tty ride the alive ATTACHED (wp3) — the app-relaunch recovery path.
    try testing.expectEqual(@as(i64, 4242), pane.pid);
    try testing.expectEqualStrings("/dev/ttys020", pane.tty.?);

    try test_util.waitEvent(&h.agent.saw_request);
    const ch = pane.id;

    // Frame A: offsets [0,5) — entirely already-applied (< 11) → dropped whole.
    try agentSendData(&h.data_agent, ch, 0, "AAAAA");
    // Frame B: offsets [5,15) — straddles the watermark. Bytes at abs 5..10
    // dropped (already applied), bytes at abs 11..14 kept. 10-byte payload:
    // indices 0..9 → abs 5..14. Keep abs >= 11 ⇒ indices 6,7,8,9.
    try agentSendData(&h.data_agent, ch, 5, "0123456789");
    // Frame C: offsets [15,20) — all beyond the watermark → kept whole.
    try agentSendData(&h.data_agent, ch, 15, "TAILX");

    // Expected landed bytes: suffix of B (indices 6..9 = "6789") + all of C.
    const expected = "6789TAILX";
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(alloc);
    try drainChannel(pane.ring, &got, alloc, expected.len);
    try testing.expectEqualStrings(expected, got.items);

    try testing.expect(a.err == null);
    h.conn.closeChannel(pane);
}

test "resumeOffset: a resume point can never be ahead of the agent's stream head (T532)" {
    // Normal resumes are untouched: behind the head, and exactly caught up.
    try testing.expectEqual(@as(u64, 11), Connection.resumeOffset(11, 1000));
    try testing.expectEqual(@as(u64, 1000), Connection.resumeOffset(1000, 1000));
    try testing.expectEqual(@as(u64, 0), Connection.resumeOffset(0, 1000));

    // Ahead of the head is impossible in a healthy stream, so it is evidence
    // that the stream restarted under this session id — clamp to the head.
    try testing.expectEqual(@as(u64, 1000), Connection.resumeOffset(43_394_044, 1000));

    // A head of 0 is ambiguous (a session that produced nothing, or a peer too
    // old to report one), so it never triggers the clamp: a wrong clamp here
    // would re-deliver bytes the client already has, and this guard exists to
    // fix a freeze, not to trade it for a double-paint.
    try testing.expectEqual(@as(u64, 11), Connection.resumeOffset(11, 0));
}

test "attachChannel: a resume point AHEAD of the agent's head is clamped, not armed (T532)" {
    // 2026-08-06: a user hard-killed the app, relaunched, and every restored
    // pane painted perfectly and was dead — no echo, no output — while the app
    // logged a successful attach at every step. This is that failure in one
    // test. The client's recorded offset (43 MB, from a manifest written before
    // the session's byte stream restarted under the same id) is far ahead of
    // the agent's actual head, so arming the §7.3 watermark at it discards
    // EVERY byte the agent will ever send: the agent's own grid snapshot, and
    // then live output, forever. The pane still paints — from the viewer's own
    // persisted snapshot — and input still reaches the child, which is exactly
    // why it reads as "repainted correctly, non-interactive, still working".
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.attach_status = .alive;
    a.snapshot_at_offset = 1000; // the agent's stream head
    try h.start();

    var outcome = try h.conn.attachChannel("session-xyz", 24, 80, 43_394_044, false);
    defer outcome.deinit();
    try testing.expectEqual(protocol.Attached.AttachStatus.alive, outcome.status);
    const pane = outcome.pane orelse return error.NoPane;

    try test_util.waitEvent(&h.agent.saw_request);
    const ch = pane.id;

    // The agent's grid snapshot lands AT its head; live output follows it.
    // Asserted BEFORE the bookkeeping below on purpose: without the clamp this
    // drain is what fails (with `error.Timeout` — nothing ever arrives), which
    // is the user-visible freeze rather than a mismatched number.
    try agentSendData(&h.data_agent, ch, 1000, "SNAPSHOT");
    try agentSendData(&h.data_agent, ch, 1008, "LIVE!");

    const expected = "SNAPSHOTLIVE!";
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(alloc);
    try drainChannel(pane.ring, &got, alloc, expected.len);
    try testing.expectEqualStrings(expected, got.items);

    // The caller is TOLD what was honored, because its own absolute offset base
    // has to be rebased too — otherwise every later `appliedOffset()`, and the
    // manifest entry written from it, stays in the phantom future and the next
    // restore freezes again.
    try testing.expectEqual(@as(u64, 1000), outcome.resume_offset);

    try testing.expect(a.err == null);
    h.conn.closeChannel(pane);
}

test "attachChannel: fresh attach (offset 0) keeps the FULL gap-fill replay (blank-window regression)" {
    // WP-D1 wedged-window regression: a fresh attach (new surface, nothing
    // applied locally — the reconnect swap and the WP-D2 relaunch restore)
    // used to arm the resync discard at `snapshot_at_offset`, which threw away
    // the agent's whole `[0, S)` replay and produced a BLANK re-attached
    // window. Offset-0 attaches must deliver every replayed byte.
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.attach_status = .alive;
    a.snapshot_at_offset = 10; // agent head; replay covers [0,10)
    try h.start();

    var outcome = try h.conn.attachChannel("session-xyz", 24, 80, 0, false);
    defer outcome.deinit();
    try testing.expectEqual(protocol.Attached.AttachStatus.alive, outcome.status);
    const pane = outcome.pane orelse return error.NoPane;

    try test_util.waitEvent(&h.agent.saw_request);
    const ch = pane.id;

    // The gap-fill replay ([0,10)) followed by live output ([10,15)): ALL of it
    // must reach the ring — nothing is "covered by a snapshot" (none is sent).
    try agentSendData(&h.data_agent, ch, 0, "0123456789");
    try agentSendData(&h.data_agent, ch, 10, "LIVE!");

    const expected = "0123456789LIVE!";
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(alloc);
    try drainChannel(pane.ring, &got, alloc, expected.len);
    try testing.expectEqualStrings(expected, got.items);

    try testing.expect(a.err == null);
    h.conn.closeChannel(pane);
}

test "attachChannel: dead status surfaces exit_code; no pane" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.attach_status = .dead;
    a.exit_code = 137;
    try h.start();

    var outcome = try h.conn.attachChannel("gone", 24, 80, 0, false);
    defer outcome.deinit();
    try testing.expectEqual(protocol.Attached.AttachStatus.dead, outcome.status);
    try testing.expectEqual(@as(i64, 137), outcome.exit_code.?);
    try testing.expect(outcome.pane == null);
}

test "attachChannel: dead+relaunchable surfaces relaunchable + the session channel (T12c)" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.attach_status = .dead;
    a.attach_relaunchable = true; // a disk-materialized tombstone, no exit_code
    try h.start();

    var outcome = try h.conn.attachChannel("reboot-floor", 24, 80, 0, false);
    defer outcome.deinit();
    try testing.expectEqual(protocol.Attached.AttachStatus.dead, outcome.status);
    try testing.expect(outcome.relaunchable);
    try testing.expect(outcome.pane == null);
    // The channel the ATTACHED arrived on is retained so a follow-up RELAUNCH can
    // target the same channel the agent will stream the respawned session on.
    try test_util.waitEvent(&a.saw_request);
    try testing.expectEqual(a.seenChannel(), outcome.channel);
    try testing.expect(outcome.channel != 0);
}

test "relaunchChannel: revives a dead session → live pane, fresh stream routes DATA (T12c)" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.attach_status = .dead;
    a.attach_relaunchable = true;
    a.relaunch_ok = true;
    a.relaunch_pid = 31337;
    try h.start();

    // 1) Dead attach learns the session channel.
    var outcome = try h.conn.attachChannel("sess-reboot", 24, 80, 0, false);
    defer outcome.deinit();
    try testing.expect(outcome.pane == null);
    const channel = outcome.channel;

    // 2) RELAUNCH on that channel → a live pane streaming from offset 0.
    const r = try h.conn.relaunchChannel("sess-reboot", channel, 24, 80, 0, 0);
    try testing.expect(r.ok);
    try testing.expect(r.found);
    try testing.expectEqual(@as(i64, 31337), r.pid);
    const pane = r.pane orelse return error.NoPane;
    try testing.expectEqual(channel, pane.id);
    try testing.expectEqualStrings("sess-reboot", pane.session_id);

    // The RELAUNCH went out on the SAME channel the dead ATTACHED came in on.
    try testing.expect(a.saw_relaunch.load(.monotonic));
    try testing.expectEqual(channel, a.relaunchChannel());

    // Fresh output on the channel (offset 0, no resync discard) lands in the ring.
    try agentSendData(&h.data_agent, pane.id, 0, "back after reboot");
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(alloc);
    try drainChannel(pane.ring, &got, alloc, "back after reboot".len);
    try testing.expectEqualStrings("back after reboot", got.items);

    try testing.expect(a.err == null);
    h.conn.closeChannel(pane);
}

test "relaunchChannel: ok=false found=false → no pane, channel torn down (T12c)" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.attach_status = .dead;
    a.attach_relaunchable = true;
    a.relaunch_ok = false; // agent reaped the tombstone between attach and relaunch
    a.relaunch_found = false;
    try h.start();

    var outcome = try h.conn.attachChannel("sess-gone", 24, 80, 0, false);
    defer outcome.deinit();
    const channel = outcome.channel;

    const r = try h.conn.relaunchChannel("sess-gone", channel, 24, 80, 0, 0);
    try testing.expect(!r.ok);
    try testing.expect(!r.found);
    try testing.expect(r.pane == null);
    // The pre-registered channel was deregistered: later DATA on it is dropped
    // without crashing (no pane owns it).
    try agentSendData(&h.data_agent, channel, 0, "should be dropped");
    try testing.expect(a.err == null);
}

test "prompt relaunch: prepareRelaunchPane holds a childless pane; sendRelaunchOnPane revives it (T12c2)" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.attach_status = .dead;
    a.attach_relaunchable = true;
    a.relaunch_ok = true;
    a.relaunch_pid = 4242;
    a.tty = "/dev/ttys021";
    try h.start();

    // 1) Dead attach learns the session channel (the viewer's prompt-policy path).
    var outcome = try h.conn.attachChannel("sess-prompt", 24, 80, 0, false);
    defer outcome.deinit();
    try testing.expect(outcome.pane == null);
    const channel = outcome.channel;

    // 2) Prepare a live-but-childless pane WITHOUT sending RELAUNCH (awaiting user
    //    consent). The ring is registered but no respawn has happened yet.
    const pane = try h.conn.prepareRelaunchPane("sess-prompt", channel);
    try testing.expectEqual(channel, pane.id);
    try testing.expectEqualStrings("sess-prompt", pane.session_id);
    try testing.expectEqual(@as(i64, 0), pane.pid); // no child yet
    try testing.expect(pane.tty == null); // no pty yet either
    try testing.expect(!a.saw_relaunch.load(.monotonic)); // no RELAUNCH sent yet

    // 3) User consents (a keystroke) → send RELAUNCH on the pane's channel.
    const res = try h.conn.sendRelaunchOnPane(pane, 24, 80, 0, 0, .{}, null);
    try testing.expect(res.ok);
    try testing.expect(res.found);
    try testing.expectEqual(@as(i64, 4242), res.pid);
    try testing.expectEqual(@as(i64, 4242), pane.pid); // pid filled in on success
    try testing.expectEqualStrings("/dev/ttys021", pane.tty.?); // fresh pty's tty too (wp3)
    try testing.expect(a.saw_relaunch.load(.monotonic));
    try testing.expectEqual(channel, a.relaunchChannel());

    // 4) Fresh output on the (already-registered) channel lands in the ring.
    try agentSendData(&h.data_agent, pane.id, 0, "prompt back");
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(alloc);
    try drainChannel(pane.ring, &got, alloc, "prompt back".len);
    try testing.expectEqualStrings("prompt back", got.items);

    try testing.expect(a.err == null);
    h.conn.closeChannel(pane);
}

test "prompt relaunch: sendRelaunchOnPane ok=false leaves the pane childless + detachable (T12c2)" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.attach_status = .dead;
    a.attach_relaunchable = true;
    a.relaunch_ok = false; // reaped between prepare and consent
    a.relaunch_found = false;
    try h.start();

    var outcome = try h.conn.attachChannel("sess-prompt-gone", 24, 80, 0, false);
    defer outcome.deinit();
    const channel = outcome.channel;

    const pane = try h.conn.prepareRelaunchPane("sess-prompt-gone", channel);
    const res = try h.conn.sendRelaunchOnPane(pane, 24, 80, 0, 0, .{}, null);
    try testing.expect(!res.ok);
    try testing.expect(!res.found);
    // The pane is NOT torn down by a failed send (unlike the auto RelaunchOutcome
    // path) — the prompt path keeps it so the surface can show a note, and threadExit
    // detaches it cleanly. No child was ever installed.
    try testing.expectEqual(@as(i64, 0), pane.pid);
    try testing.expect(a.err == null);
    h.conn.detachChannel(pane);
}

test "attachChannel: not_found surfaces; no pane" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.attach_status = .not_found;
    try h.start();

    var outcome = try h.conn.attachChannel("nope", 24, 80, 0, false);
    defer outcome.deinit();
    try testing.expectEqual(protocol.Attached.AttachStatus.not_found, outcome.status);
    try testing.expect(outcome.pane == null);
}

test "attachChannel: an ATTACHED that sets attached_elsewhere still yields a pane (wire shape, T703)" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.attach_status = .alive;
    a.attached_elsewhere_first = true; // only this fake ever sets the field
    try h.start();

    // This pins a WIRE SHAPE, not a behavior: no agent sets `attached_elsewhere`
    // (T703), so the only producer is the fake above. What is asserted is that
    // the flag rides out onto the outcome for a caller that wants to log it, and
    // that it does NOT withhold the pane — the client used to drop the pane here
    // and retry with `force = true`, a round trip for an answer it can never be
    // given. A future refusal is a capability-gated addition, and it gets its own
    // test then.
    var first = try h.conn.attachChannel("contended", 24, 80, 0, false);
    defer first.deinit();
    try testing.expect(first.attached_elsewhere);
    const pane = first.pane orelse return error.NoPane;
    try testing.expectEqual(protocol.Attached.AttachStatus.alive, first.status);

    // And `force` changes nothing on the second attach: it rides the frame, the
    // agent ignores it, the pane comes back either way.
    var second = try h.conn.attachChannel("contended", 24, 80, 0, true);
    defer second.deinit();
    try testing.expect(!second.attached_elsewhere);
    const pane2 = second.pane orelse return error.NoPane;

    try testing.expectEqual(@as(u32, 2), a.attach_count.load(.monotonic));
    h.conn.closeChannel(pane);
    h.conn.closeChannel(pane2);
}

test "attachChannelRefusable: ATTACH_FAILED is the ATTACH's answer, with its reason (T657)" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.refuse_attach = protocol.AttachFailed.Reason.malformed_request;
    try h.start();

    var refusal: protocol.RefusalCopy = .{};
    const err = h.conn.attachChannelRefusable("sess-1", 24, 80, 0, false, null, &refusal);

    // A refusal, not a wrong-type frame and not a timeout: the whole point is
    // that the caller learns WHY in milliseconds.
    try testing.expectError(error.AttachRefused, err);
    try testing.expectEqualStrings("malformed_request", refusal.reason());
    try testing.expectEqualStrings("why-it-said-no", refusal.detail().?);
}

test "attachChannelRefusable: a reason we cannot parse is still a refusal, not a timeout (T657)" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    // A NEWER agent could reshape the payload; degrading "refused, reason
    // unknown" into a 10 s timeout would be strictly worse than saying so
    // generically.
    a.refuse_attach = "a_token_this_build_never_heard_of";
    try h.start();

    var refusal: protocol.RefusalCopy = .{};
    try testing.expectError(
        error.AttachRefused,
        h.conn.attachChannelRefusable("sess-1", 24, 80, 0, false, null, &refusal),
    );
    // Carried through verbatim — the SENTENCE is chosen client-side by
    // `termio/attach_failed_notice.zig`, which renders an unknown token
    // generically rather than echoing it at a user.
    try testing.expectEqualStrings("a_token_this_build_never_heard_of", refusal.reason());
}

test "attachChannel: an agent too old to refuse out loud still just times out (T657)" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.silent_attach = true; // never advertised `attach_failed`; drops the request
    try h.start();
    // Keep the fallback quick: the point is WHICH error, not how long we wait.
    h.conn.rpc_open_timeout_ns = 200 * std.time.ns_per_ms;

    var refusal: protocol.RefusalCopy = .{};
    try testing.expectError(
        error.Timeout,
        h.conn.attachChannelRefusable("sess-1", 24, 80, 0, false, null, &refusal),
    );
    // ...and the refusal is untouched, which is how a caller tells "known
    // reason" from "no more than we knew before" and keeps the generic text.
    try testing.expectEqual(@as(usize, 0), refusal.reason().len);
}

/// T3254: an agent that answers the way the REAL one does — OPENED/ATTACHED on
/// its OWN session channel, never the request's — so the client has to use the
/// by-type rendezvous, and that holds back its answer to the FIRST request until
/// the SECOND has arrived. The client serializes OPEN/ATTACH, so the second
/// request is only sent once the first has timed out: the held answer therefore
/// arrives exactly when it used to be handed to the wrong pane.
const LateReplyAgent = struct {
    ctrl: *MockAgent,
    alloc: Allocator,
    caps: []const []const u8,
    /// Echo `req_id` on replies — what `capability.reply_correlation` promises.
    echo_ids: bool = true,
    /// Never answer the first request at all (an old agent dropping a request it
    /// could not serve), instead of answering it late.
    drop_first: bool = false,

    count: u32 = 0,
    held: ?Held = null,
    mtx: std.Thread.Mutex = .{},
    detached: [8]u128 = undefined,
    detached_len: usize = 0,
    err: ?anyerror = null,

    const Held = struct {
        type: protocol.FrameType,
        req_id: ?u64,
        session: [16]u8 = undefined,
        session_len: usize = 0,
        k: u32,
    };

    /// The agent-minted channel a session's replies ride: one per session id
    /// for ATTACH (an attach re-binds the session's own channel, as the real
    /// agent does), one per request for OPEN.
    fn attachChannelFor(session: []const u8) u128 {
        return 0xA77A_0000 + @as(u128, std.hash.Crc32.hash(session));
    }

    fn openChannelFor(k: u32) u128 {
        return 0x0BE0_0000 + @as(u128, k);
    }

    fn detachedChannels(self: *LateReplyAgent, out: []u128) usize {
        self.mtx.lock();
        defer self.mtx.unlock();
        @memcpy(out[0..self.detached_len], self.detached[0..self.detached_len]);
        return self.detached_len;
    }

    fn run(self: *LateReplyAgent) void {
        self.body() catch |e| {
            self.err = e;
        };
    }

    fn reply(self: *LateReplyAgent, h: Held) !void {
        const id = if (self.echo_ids) h.req_id else null;
        if (h.type == .open) {
            var buf: [16]u8 = undefined;
            const sid = try std.fmt.bufPrint(&buf, "open-{d}", .{h.k});
            try self.ctrl.sendJson(.opened, openChannelFor(h.k), protocol.Opened{
                .session_id = sid,
                .pid = 100 + @as(i64, h.k),
                .req_id = id,
            });
        } else {
            const sid = h.session[0..h.session_len];
            try self.ctrl.sendJson(.attached, attachChannelFor(sid), protocol.Attached{
                .status = .alive,
                .rows = 24,
                .cols = 80,
                .pid = 200 + @as(i64, h.k),
                .req_id = id,
            });
        }
    }

    fn body(self: *LateReplyAgent) !void {
        _ = try self.ctrl.handshakeCaps(self.caps);
        while (true) {
            const frame = (try self.ctrl.nextFrame()) orelse return;
            switch (frame.type) {
                .open, .attach => {
                    const Shape = struct { req_id: ?u64 = null, session_id: ?[]const u8 = null };
                    const p = try protocol.parseJson(Shape, self.alloc, frame.payload);
                    defer p.deinit();
                    var h: Held = .{ .type = frame.type, .req_id = p.value.req_id, .k = self.count };
                    if (p.value.session_id) |sid| {
                        @memcpy(h.session[0..sid.len], sid);
                        h.session_len = sid.len;
                    }
                    self.count += 1;
                    if (h.k == 0) {
                        if (!self.drop_first) self.held = h;
                        continue;
                    }
                    if (self.held) |late| {
                        self.held = null;
                        try self.reply(late);
                    }
                    try self.reply(h);
                },
                .detach => {
                    self.mtx.lock();
                    defer self.mtx.unlock();
                    if (self.detached_len < self.detached.len) {
                        self.detached[self.detached_len] = frame.channel;
                        self.detached_len += 1;
                    }
                },
                else => {},
            }
        }
    }
};

const LateReplyHarness = struct {
    alloc: Allocator,
    ctrl_lb: Loopback,
    data_lb: Loopback,
    conn: *Connection,
    ctrl_agent: MockAgent,
    agent: LateReplyAgent,
    thread: ?std.Thread = null,

    fn create(alloc: Allocator, caps: []const []const u8) !*LateReplyHarness {
        const h = try alloc.create(LateReplyHarness);
        h.* = .{
            .alloc = alloc,
            .ctrl_lb = Loopback.init(alloc),
            .data_lb = Loopback.init(alloc),
            .conn = undefined,
            .ctrl_agent = undefined,
            .agent = undefined,
        };
        h.conn = try Connection.createOpts(
            alloc,
            h.ctrl_lb.clientStream(),
            h.data_lb.clientStream(),
            .{ .transfer_encoding = .raw },
            .{
                .heartbeat_interval_ms = 100_000,
                // Short, so the first request times out quickly; the second is
                // answered at once, well inside it.
                .rpc_open_timeout_ns = 300 * std.time.ns_per_ms,
            },
        );
        h.ctrl_agent = MockAgent.init(alloc, h.ctrl_lb.agentStream(), .raw);
        h.agent = .{ .ctrl = &h.ctrl_agent, .alloc = alloc, .caps = caps };
        return h;
    }

    fn start(h: *LateReplyHarness) !void {
        // thread-stack-audit: test harness agent, test-only (T3075)
        h.thread = try std.Thread.spawn(.{}, LateReplyAgent.run, .{&h.agent});
        try h.conn.start();
        _ = try h.conn.waitHandshake();
    }

    fn waitStrays(h: *LateReplyHarness, replies: u32, detaches: usize) !void {
        var deadline = test_util.Deadline.start("the late reply to be recognised as stray and its session detached");
        while (true) {
            var buf: [8]u128 = undefined;
            if (h.conn.stray_replies.load(.monotonic) >= replies and
                h.agent.detachedChannels(&buf) >= detaches) return;
            try deadline.yield();
        }
    }

    fn destroy(h: *LateReplyHarness) void {
        h.conn.shutdown();
        if (h.thread) |t| t.join();
        h.conn.destroy(h.alloc);
        h.ctrl_agent.deinit();
        h.ctrl_lb.deinit();
        h.data_lb.deinit();
        h.alloc.destroy(h);
    }
};

const caps_correlated = [_][]const u8{
    protocol.capability.open_failed,
    protocol.capability.attach_failed,
    protocol.capability.reply_correlation,
};
const caps_answers_all = [_][]const u8{ protocol.capability.open_failed, protocol.capability.attach_failed };

/// The T3254 shape for ATTACH: pane 1's ATTACH times out, pane 2 attaches a
/// DIFFERENT session, and pane 1's late ATTACHED arrives first. Pane 2 must
/// come up on its OWN session's channel, and pane 1's session must be detached
/// again rather than left bound to a channel nobody reads.
fn expectLateAttachIsNotAdopted(caps: []const []const u8, echo_ids: bool) !void {
    const alloc = testing.allocator;
    const h = try LateReplyHarness.create(alloc, caps);
    defer h.destroy();
    h.agent.echo_ids = echo_ids;
    try h.start();

    try testing.expectError(error.Timeout, h.conn.attachChannel("sess-A", 24, 80, 0, false));

    var outcome = try h.conn.attachChannel("sess-B", 24, 80, 0, false);
    defer outcome.deinit();
    const pane = outcome.pane orelse return error.NoPane;
    // Before the fix this was sess-A's channel and pid 200: pane 2 adopted
    // pane 1's session.
    try testing.expectEqual(LateReplyAgent.attachChannelFor("sess-B"), outcome.channel);
    try testing.expectEqual(@as(i64, 201), pane.pid);

    try h.waitStrays(1, 1);
    var buf: [8]u128 = undefined;
    const n = h.agent.detachedChannels(&buf);
    try testing.expectEqual(@as(usize, 1), n);
    try testing.expectEqual(LateReplyAgent.attachChannelFor("sess-A"), buf[0]);
    try testing.expect(h.agent.err == null);
    h.conn.detachChannel(pane);
}

test "T3254: a late ATTACHED is never handed to the next pane's ATTACH (agent echoes req_id)" {
    try expectLateAttachIsNotAdopted(&caps_correlated, true);
}

test "T3254: a late ATTACHED is discarded by count against an agent that does not echo" {
    // Today's installed agents: they answer every ATTACH (`attach_failed`) but
    // carry no id, so the client recognises the late reply by ORDER.
    try expectLateAttachIsNotAdopted(&caps_answers_all, false);
}

test "T3254: a late OPENED is never adopted by the next pane's OPEN, and its fresh session is detached" {
    inline for (.{ .{ &caps_correlated, true }, .{ &caps_answers_all, false } }) |mode| {
        const alloc = testing.allocator;
        const h = try LateReplyHarness.create(alloc, mode[0]);
        defer h.destroy();
        h.agent.echo_ids = mode[1];
        try h.start();

        try testing.expectError(error.Timeout, h.conn.openChannel(.{ .rows = 24, .cols = 80 }));
        const pane = try h.conn.openChannel(.{ .rows = 24, .cols = 80 });
        try testing.expectEqualStrings("open-1", pane.session_id);
        try testing.expectEqual(LateReplyAgent.openChannelFor(1), pane.id);

        try h.waitStrays(1, 1);
        var buf: [8]u128 = undefined;
        try testing.expectEqual(@as(usize, 1), h.agent.detachedChannels(&buf));
        try testing.expectEqual(LateReplyAgent.openChannelFor(0), buf[0]);
        h.conn.closeChannel(pane);
    }
}

test "T3254: re-attaching the SAME session after a timeout keeps it bound (no DETACH on top)" {
    // The retry's answer rides the same session channel right behind the late
    // one. Detaching on the late one would land after the retry's re-bind and
    // silently stop the pane that just came up.
    const alloc = testing.allocator;
    const h = try LateReplyHarness.create(alloc, &caps_correlated);
    defer h.destroy();
    try h.start();

    try testing.expectError(error.Timeout, h.conn.attachChannel("sess-A", 24, 80, 0, false));
    var outcome = try h.conn.attachChannel("sess-A", 24, 80, 0, false);
    defer outcome.deinit();
    const pane = outcome.pane orelse return error.NoPane;
    try testing.expectEqual(@as(i64, 201), pane.pid); // the retry's own answer

    try h.waitStrays(1, 0);
    // A DETACH would have been enqueued in the same critical section that
    // counted the stray, so the counter below is already final; the agent's
    // view is checked as well, after a round trip that must follow it.
    var probe = try h.conn.attachChannel("sess-C", 24, 80, 0, false);
    defer probe.deinit();
    var buf: [8]u128 = undefined;
    try testing.expectEqual(@as(usize, 0), h.agent.detachedChannels(&buf));
    try testing.expectEqual(@as(u32, 0), h.conn.stray_detaches.load(.monotonic));
    if (probe.pane) |p| h.conn.detachChannel(p);
    h.conn.detachChannel(pane);
}

test "T3254: an old agent that drops a request does not cost the NEXT request its answer" {
    // No `attach_failed`: such an agent may never answer an ATTACH it could not
    // serve, so a timed-out request is NOT counted as owed — counting it would
    // swallow the next pane's genuine reply as "the late one".
    const alloc = testing.allocator;
    const h = try LateReplyHarness.create(alloc, &.{});
    defer h.destroy();
    h.agent.echo_ids = false;
    h.agent.drop_first = true;
    try h.start();

    try testing.expectError(error.Timeout, h.conn.attachChannel("sess-A", 24, 80, 0, false));
    var outcome = try h.conn.attachChannel("sess-B", 24, 80, 0, false);
    defer outcome.deinit();
    const pane = outcome.pane orelse return error.NoPane;
    try testing.expectEqual(LateReplyAgent.attachChannelFor("sess-B"), outcome.channel);
    try testing.expectEqual(@as(u32, 0), h.conn.stray_replies.load(.monotonic));
    h.conn.detachChannel(pane);
}

test "T4373: a second ATTACH of a session this connection already shows never takes it from the live pane" {
    // The real agent answers an ATTACH on the session's OWN channel, so the
    // second ATTACH of a session we already show comes back on a channel a
    // live pane owns. Before T4373 the channel table replaced that pane's ring
    // with the newcomer's: the old pane went silent and the new pane showed a
    // shell that was already running. Now the newcomer is refused and the
    // live pane keeps its stream; `hasLivePaneFor` is how a caller asks first.
    const alloc = testing.allocator;
    const h = try LateReplyHarness.create(alloc, &caps_correlated);
    defer h.destroy();
    h.agent.drop_first = true; // the fake holds its first request; spend it
    try h.start();
    try testing.expectError(error.Timeout, h.conn.attachChannel("warm-up", 24, 80, 0, false));

    try testing.expect(!h.conn.hasLivePaneFor("sess-A"));
    var first = try h.conn.attachChannel("sess-A", 24, 80, 0, false);
    defer first.deinit();
    const pane = first.pane orelse return error.NoPane;
    try testing.expect(h.conn.hasLivePaneFor("sess-A"));
    try testing.expect(!h.conn.hasLivePaneFor("sess-B"));
    try testing.expect(!h.conn.hasLivePaneFor(""));
    const channels_before = h.conn.channels.count();

    try testing.expectError(error.ChannelInUse, h.conn.attachChannel("sess-A", 24, 80, 0, false));
    // The live pane still owns the channel and is still the one tracked.
    try testing.expectEqual(channels_before, h.conn.channels.count());
    try testing.expect(h.conn.hasLivePaneFor("sess-A"));
    try testing.expect(h.conn.channels.withChannel(pane.id, {}, struct {
        fn f(_: void, _: *ring.Channel) void {}
    }.f));

    h.conn.detachChannel(pane);
    try testing.expect(!h.conn.hasLivePaneFor("sess-A"));
    try testing.expect(h.agent.err == null);
}

test "acceptsReply: each negative reply answers its own request, and nothing else" {
    // `open_failed` answers OPEN and `attach_failed` answers ATTACH — never the
    // other way round. Crossed, a refused OPEN would satisfy a parked ATTACH
    // and the pane would report the wrong failure entirely.
    try testing.expect(Connection.acceptsReply(.opened, .open_failed));
    try testing.expect(Connection.acceptsReply(.attached, .attach_failed));
    try testing.expect(!Connection.acceptsReply(.opened, .attach_failed));
    try testing.expect(!Connection.acceptsReply(.attached, .open_failed));
    // Same type is always a reply; an unrelated type never is.
    try testing.expect(Connection.acceptsReply(.attached, .attached));
    try testing.expect(!Connection.acceptsReply(.attached, .relaunched));
}

test "FLOW pause: a full undrained ring makes the agent receive FLOW{channel, pause} (§4.3)" {
    const alloc = testing.allocator;
    // Small control/data loopback; a tiny-capacity channel so a little DATA fills it.
    var ctrl_lb = Loopback.init(alloc);
    defer ctrl_lb.deinit();
    var data_lb = Loopback.init(alloc);
    defer data_lb.deinit();

    // A small channel (no pane needed for the pure FLOW path); capacity 64,
    // high_water 48 so ~48 undrained bytes trip the pause edge. Created BEFORE
    // the connection so its `deinit` defer runs LAST — the data reader that
    // pushes into this ring must be joined before the ring is freed (T693).
    const ch_id: u128 = 0xF10F10;
    var ch = try ring.Channel.init(alloc, ch_id, .{ .capacity = 64, .high_water = 48, .low_water = 8 });
    defer ch.deinit(alloc);

    const conn = try Connection.createOpts(
        alloc,
        ctrl_lb.clientStream(),
        data_lb.clientStream(),
        .{ .transfer_encoding = .raw },
        .{ .heartbeat_interval_ms = 100_000 },
    );
    defer conn.destroy(alloc);
    try conn.registerChannel(&ch);

    var ctrl_agent = MockAgent.init(alloc, ctrl_lb.agentStream(), .raw);
    defer ctrl_agent.deinit();
    var data_agent = MockAgent.init(alloc, data_lb.agentStream(), .raw);
    defer data_agent.deinit();

    // The control agent answers the handshake (and would PONG, but we never PING).
    var hctx = HandshakeAgentCtx{ .agent = &ctrl_agent };
    const cth = try std.Thread.spawn(.{}, HandshakeAgentCtx.run, .{&hctx});
    // Same disarming errdefer as the inbound-routing test: an early failure
    // must not leave this thread parked on a read into `ctrl_agent` after the
    // body returns, and a second join after the explicit one is UB.
    var cth_joined = false;
    errdefer if (!cth_joined) {
        conn.shutdown();
        cth.join();
    };

    try conn.start();
    _ = try conn.waitHandshake();
    cth.join();
    cth_joined = true;

    // Drive enough DATA (never draining the ring) to cross high-water.
    const block = [_]u8{'x'} ** 16;
    var off: u64 = 0;
    var i: usize = 0;
    while (i < 8) : (i += 1) {
        try agentSendData(&data_agent, ch_id, off, &block);
        off += block.len;
    }

    // The client's data reader must emit exactly a FLOW{pause} for this channel on
    // the control lane. Read control frames until we see it.
    var saw_pause = false;
    var guard: usize = 0;
    while (!saw_pause) {
        guard += 1;
        if (guard > 1000) return error.NoFlowPause;
        const frame = (try ctrl_agent.nextFrame()) orelse break;
        if (frame.type == .flow) {
            const flow = try protocol.Flow.decode(frame.payload);
            try testing.expectEqual(ch_id, flow.channel);
            try testing.expectEqual(protocol.FlowOp.pause, flow.op);
            saw_pause = true;
        }
    }
    try testing.expect(saw_pause);

    conn.shutdown();
    conn.deregisterChannel(ch_id);
}

test "closeChannel sends CLOSE and deregisters; later DATA is dropped" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    try h.start();

    const pane = try h.conn.openChannel(.{ .rows = 24, .cols = 80 });
    try test_util.waitEvent(&h.agent.saw_request);
    const ch = pane.id;

    h.conn.closeChannel(pane);
    // The agent must receive a CLOSE frame.
    try test_util.waitEvent(&h.agent.close_detach_seen);
    try testing.expect(h.agent.saw_close.load(.monotonic));
    try testing.expect(!h.agent.saw_detach.load(.monotonic));

    // A later DATA to that (now-unknown) channel id must be dropped, not crash.
    try agentSendData(&h.data_agent, ch, 0, "after-close");
    // Nudge the data reader a moment; nothing should crash (we can't read a freed
    // ring, but the connection's data reader simply drops the unknown channel).
    std.Thread.yield() catch {};
}

test "detachChannel sends DETACH (not CLOSE) and deregisters" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    try h.start();

    const pane = try h.conn.openChannel(.{ .rows = 24, .cols = 80 });
    try test_util.waitEvent(&h.agent.saw_request);
    const ch = pane.id;

    h.conn.detachChannel(pane);
    try test_util.waitEvent(&h.agent.close_detach_seen);
    try testing.expect(h.agent.saw_detach.load(.monotonic));
    try testing.expect(!h.agent.saw_close.load(.monotonic));

    // Later DATA to the deregistered channel is dropped, no crash.
    try agentSendData(&h.data_agent, ch, 0, "after-detach");
    std.Thread.yield() catch {};
}

test "shutdown unblocks a parked OPEN caller with an error" {
    const alloc = testing.allocator;
    var ctrl_lb = Loopback.init(alloc);
    defer ctrl_lb.deinit();
    var data_lb = Loopback.init(alloc);
    defer data_lb.deinit();

    const conn = try Connection.createOpts(
        alloc,
        ctrl_lb.clientStream(),
        data_lb.clientStream(),
        .{ .transfer_encoding = .raw },
        .{ .heartbeat_interval_ms = 100_000 },
    );
    defer conn.destroy(alloc);

    // An agent that handshakes but NEVER replies to OPEN, so the call parks.
    var agent = MockAgent.init(alloc, ctrl_lb.agentStream(), .raw);
    defer agent.deinit();
    var hctx = HandshakeAgentCtx{ .agent = &agent };
    const ath = try std.Thread.spawn(.{}, HandshakeAgentCtx.run, .{&hctx});
    // T536 audit: disarming errdefer — see the handshake test above.
    var ath_joined = false;
    errdefer if (!ath_joined) {
        conn.shutdown();
        ath.join();
    };

    try conn.start();
    _ = try conn.waitHandshake();
    ath.join();
    ath_joined = true;

    // Park an openChannel on a background thread; shutdown must wake it with an err.
    const OpenCaller = struct {
        conn: *Connection,
        result: anyerror!void = {},
        done: std.Thread.ResetEvent = .{},
        fn run(s: *@This()) void {
            if (s.conn.openChannel(.{ .rows = 24, .cols = 80 })) |_| {
                s.result = error.UnexpectedSuccess;
            } else |e| {
                s.result = e;
            }
            s.done.set();
        }
    };
    var oc = OpenCaller{ .conn = conn };
    const oth = try std.Thread.spawn(.{}, OpenCaller.run, .{&oc});
    // T536 audit: the shutdown below fails the parked OPEN, so on a failed
    // wait the caller thread still exits — join it rather than leak it.
    var oth_joined = false;
    errdefer if (!oth_joined) oth.join();

    // Give the OPEN a moment to register its pending slot, then shut down.
    // (No reply will come; shutdown is what unblocks it.)
    conn.shutdown();
    try test_util.waitEvent(&oc.done);
    oth.join();
    oth_joined = true;
    try testing.expectError(error.ConnectionClosed, oc.result);
}
