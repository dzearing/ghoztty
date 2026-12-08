//! Crash reports go up on their own (T4103) - the Windows half of
//! `crash/auto_send.zig`.
//!
//! At launch `begin` reads the `crash-reports` setting, the exit ledger's
//! "the run before this one crashed" verdict (T2862), the pending reports and
//! the collector, and asks `auto_send.decide` what to do:
//!
//!   send   a detached background thread sends every pending, not-declined
//!          report through `crash/send.zig` - byte for byte what
//!          `+crash-report --send` sends - retrying each with backoff, and
//!          leaving a failure pending for the next launch
//!   ask    the crash-reopen balloon (T2862) says "Click to send the crash
//!          report" instead of "to see the crash report", and its click opens
//!          the Send / Always Send / Don't Send dialog (`askAndAct`)
//!
//! Why a balloon then a dialog rather than a dialog at launch: the crash
//! already happened, the windows are coming back, and a modal question
//! standing in front of them is the opposite of the non-blocking notice this
//! wants. The balloon is the Windows counterpart of the Mac's own
//! "quit unexpectedly" moment and costs the user nothing if ignored - an
//! unanswered ask sends nothing and declines nothing.
//!
//! "Always Send" writes `crash-reports = always` to the user's config file
//! through `ConfigFileStore` (the Settings window's writer, so it gets the
//! same backup) and sends. "Don't Send" leaves a `.declined` marker beside
//! each pending report, so a later "Always" never sends it behind the user's
//! back.
//!
//! Report a Problem (T4113) is the user-initiated half: the Help menu row and
//! the palette row both land in `reportProblem`, which asks for an optional
//! note, writes a `kind=feedback` report (the note, the context lines and the
//! log tail; no dump) into the crash folder, and sends it - with anything
//! else still pending - through the same sender, at once.
//!
//! Every step logs a `crash-send:` line - that is what
//! `test\win32\crash-upload.ps1` reads back.

const std = @import("std");
const thread_stack = @import("../../os/thread_stack.zig");
const Allocator = std.mem.Allocator;
const build_config = @import("../../build_config.zig");
const configpkg = @import("../../config.zig");
const internal_os = @import("../../os/main.zig");
const crash = @import("../../crash/main.zig");
const w32 = @import("win32.zig");
const App = @import("App.zig");
const ConfirmDialog = @import("ConfirmDialog.zig");
const ConfigFileStore = @import("ConfigFileStore.zig");
const ConfigFileText = @import("ConfigFileText.zig");

const upload = crash.upload;
const auto_send = crash.auto_send;
const log = std.log.scoped(.win32);

/// Debug-only: answer the ask dialog without showing it (`send`, `always`
/// or `decline`), so the acceptance script can drive every answer off the
/// input desktop. A release build never reads it.
pub const answer_env = "GHOZTTY_CRASH_ASK_ANSWER";

/// Debug-only: the first-attempt delay in ms, so a test is not waiting out
/// the launch grace period.
pub const delay_env = "GHOZTTY_CRASH_SEND_DELAY_MS";

/// What `begin` decided, for the caller's balloon wording.
pub fn begin(app: *App, crashed_last_run: bool) auto_send.Action {
    const alloc = app.core_app.alloc;
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const a = arena.allocator();

    const setting = app.config.@"crash-reports";
    const dsn = resolveDsn(a);
    const todo = pendingAuto(a) catch |err| {
        log.warn("crash-send: could not read the crash folder err={}", .{err});
        return .nothing;
    };
    const action = auto_send.decide(.{
        .setting = setting,
        .crashed_last_run = crashed_last_run,
        .pending = todo.len,
        .configured = dsn != null,
    });
    log.info("crash-send: decide setting={s} crashed={} pending={d} configured={} action={s}", .{
        @tagName(setting), crashed_last_run, todo.len, dsn != null, @tagName(action),
    });
    switch (action) {
        .nothing => {},
        .send => spawnSender(alloc, dsn.?, firstDelay(alloc)),
        .ask => {
            app.crash_send_ask = true;
            if (debugAnswer(a)) |answer| {
                log.info("crash-send: ask answered by {s}={s}", .{ answer_env, @tagName(answer) });
                act(app, answer);
            }
        },
    }
    return action;
}

/// The balloon was clicked under `ask`: show the dialog and do what it says.
pub fn askAndAct(app: *App) void {
    const L = std.unicode.utf8ToUtf16LeStringLiteral;
    const dpi: f32 = @floatFromInt(if (app.msg_hwnd) |h| w32.GetDpiForWindow(h) else 96);
    const result = ConfirmDialog.show(app, null, @max(1.0, dpi / 96.0), null, .{
        .title = L("Ghoztty closed unexpectedly"),
        .text = L("Send the crash report so the problem can be found and fixed?"),
        .note = L("The report holds what the program was doing when it crashed, never what was on your screen, and your account name is taken out of it."),
        .icon = .info,
        // Sending is the answer the notice asked for; Enter takes it.
        .default_cancel = false,
        .ok_label = L("Send"),
        .alt_label = L("Always Send"),
        .cancel_label = L("Don't Send"),
    });
    act(app, switch (result) {
        .ok => .send,
        .alt => .always,
        .cancel => .decline,
    });
}

pub const Answer = enum { send, always, decline };

/// What `submitProblem` did, for the dialog's follow-up and the IPC seam.
pub const Submitted = struct {
    /// The report's stem in the crash folder; empty when none was written.
    stem: []const u8 = "",
    /// A sender was started (a collector is configured).
    sending: bool = false,
};

/// Report a Problem... (T4113), from the Help menu or the palette: ask for an
/// optional note, then write and send the report. `owner` is the window the
/// dialog belongs to; `refocus` gets focus back after it closes.
pub fn reportProblem(app: *App, owner: ?w32.HWND, scale: f32, refocus: ?w32.HWND) void {
    const L = std.unicode.utf8ToUtf16LeStringLiteral;
    var buf: [upload_note_bytes]u8 = undefined;
    const note = ConfirmDialog.prompt(app, owner, scale, refocus, .{
        .title = L("Report a Problem"),
        .text = L("Send a problem report? Say what went wrong, if you like (optional)."),
        .note = comptime blk: {
            @setEvalBranchQuota(10_000);
            break :blk L("The report holds your note, which version this is, details about this PC, and the app's recent log - never what was on your screen, and your account name is taken out of it. Any crash reports not yet sent go with it.");
        },
        .icon = .info,
        .default_cancel = false,
        .ok_label = L("Send"),
        .input = L(""),
    }, &buf) orelse {
        log.info("crash-send: report a problem cancelled", .{});
        return;
    };
    var stem_buf: [64]u8 = undefined;
    const r = submitProblem(app, note, &stem_buf);
    if (r.stem.len == 0) {
        _ = ConfirmDialog.show(app, owner, scale, refocus, .{
            .title = L("Report a Problem"),
            .text = L("The problem report could not be written."),
            .style = .ok_only,
            .icon = .warning,
        });
    } else if (!r.sending) {
        _ = ConfirmDialog.show(app, owner, scale, refocus, .{
            .title = L("Report a Problem"),
            .text = L("The report was saved, but this build has nowhere to send it."),
            .note = L("It stays in the crash reports folder, and `ghoztty +crash-report --send` can send it later."),
            .style = .ok_only,
            .icon = .info,
        });
    }
}

/// The dialog's field is read into a buffer this size; the report keeps the
/// first `note_max` bytes of it.
const upload_note_bytes = 2048;

/// Write the problem report carrying `note` and start sending it with every
/// other pending report. The dialog's answer and the IPC seam both end here.
pub fn submitProblem(app: *App, note: []const u8, stem_buf: []u8) Submitted {
    const alloc = app.core_app.alloc;
    const stem = crash.windows.writeFeedbackReport(note, stem_buf) orelse {
        log.warn("crash-send: report a problem wrote no report", .{});
        return .{};
    };
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const dsn = resolveDsn(arena.allocator()) orelse {
        log.info("crash-send: report a problem saved {s}; no collector configured, left pending", .{stem});
        return .{ .stem = stem };
    };
    log.info("crash-send: report a problem saved {s}; sending", .{stem});
    spawnSender(alloc, dsn, 0);
    return .{ .stem = stem, .sending = true };
}

fn act(app: *App, answer: Answer) void {
    app.crash_send_ask = false;
    const alloc = app.core_app.alloc;
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const a = arena.allocator();
    switch (answer) {
        .decline => declineAll(a),
        .always => {
            persistAlways(a);
            if (resolveDsn(a)) |d| spawnSender(alloc, d, firstDelay(alloc));
        },
        .send => if (resolveDsn(a)) |d| spawnSender(alloc, d, firstDelay(alloc)),
    }
}

fn debugAnswer(a: Allocator) ?Answer {
    if (comptime !build_config.is_debug) return null;
    const v = std.process.getEnvVarOwned(a, answer_env) catch return null;
    return std.meta.stringToEnum(Answer, std.mem.trim(u8, v, " \t\r\n"));
}

fn resolveDsn(a: Allocator) ?[]const u8 {
    const env = internal_os.getenv(a, upload.dsn_env) catch null;
    const text = upload.resolveDsn(null, if (env) |e| e.value else null) orelse return null;
    _ = upload.Dsn.parse(text) catch {
        log.warn("crash-send: the collector DSN is not a valid Sentry DSN; nothing is sent", .{});
        return null;
    };
    return text;
}

fn pendingAuto(a: Allocator) ![]upload.Pending {
    const d = try crash.defaultDir(a);
    const names = try crash.send.readNames(a, &d);
    return upload.pendingAuto(a, names);
}

fn declineAll(a: Allocator) void {
    const d = crash.defaultDir(a) catch return;
    const todo = pendingAuto(a) catch return;
    var dir = std.fs.openDirAbsolute(d.path, .{}) catch return;
    defer dir.close();
    for (todo) |p| {
        crash.send.decline(dir, p.stem) catch |err| {
            log.warn("crash-send: could not mark {s} declined err={}", .{ p.stem, err });
            continue;
        };
        log.info("crash-send: declined {s}", .{p.stem});
    }
}

/// `crash-reports = always` into the user's config file (the Settings
/// window's writer and backups), so the choice outlives this launch.
fn persistAlways(a: Allocator) void {
    const path = configpkg.preferredDefaultFilePath(a) catch |err| {
        log.warn("crash-send: no config file path err={}", .{err});
        return;
    };
    const backups = ConfigFileStore.defaultBackupDir(a) catch |err| {
        log.warn("crash-send: no config backup folder err={}", .{err});
        return;
    };
    var store = ConfigFileStore.init(a, path, backups, .{}) catch return;
    defer store.deinit();
    const Set = struct {
        pub fn apply(_: @This(), f: *ConfigFileText) !void {
            try f.set("crash-reports", "always");
        }
    };
    var change = store.edit(a, Set{}) catch |err| {
        log.warn("crash-send: could not write crash-reports = always to {s} err={}", .{ path, err });
        return;
    };
    change.deinit();
    log.info("crash-send: wrote crash-reports = always to {s}", .{path});
}

var send_lock: std.Thread.Mutex = .{};

const Job = struct {
    gpa: Allocator,
    dsn: []u8,
    delay_ms: u32,
};

fn spawnSender(gpa: Allocator, dsn: []const u8, delay_ms: u32) void {
    const job = gpa.create(Job) catch return;
    const owned = gpa.dupe(u8, dsn) catch {
        gpa.destroy(job);
        return;
    };
    job.* = .{ .gpa = gpa, .dsn = owned, .delay_ms = delay_ms };
    const t = std.Thread.spawn(thread_stack.config, run, .{job}) catch |err| {
        log.warn("crash-send: could not start the send thread err={}", .{err});
        gpa.free(owned);
        gpa.destroy(job);
        return;
    };
    t.detach();
}

fn firstDelay(gpa: Allocator) u32 {
    const default = auto_send.backoffMs(0).?;
    if (comptime !build_config.is_debug) return default;
    const v = std.process.getEnvVarOwned(gpa, delay_env) catch return default;
    defer gpa.free(v);
    return std.fmt.parseInt(u32, std.mem.trim(u8, v, " \t\r\n"), 10) catch default;
}

/// The send thread. Reads the pending set itself (a report written between
/// `begin` and here is included), sends each, retries a failure with
/// `auto_send.backoffMs`, and gives up on it for this launch after
/// `max_attempts` - it stays pending, and the next launch tries again.
fn run(job: *Job) void {
    defer {
        job.gpa.free(job.dsn);
        job.gpa.destroy(job);
    }
    // Page-backed, not the app's allocator: this thread can outlive nothing
    // it borrows, and the app may be quitting while an upload is in flight.
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();

    std.Thread.sleep(@as(u64, job.delay_ms) * std.time.ns_per_ms);

    // One sender at a time (T4113): a Report a Problem send can start while
    // the launch-time one is still working through the same reports, and two
    // threads reading the same pending set would post a report twice. The
    // second waits, then reads the set afresh - by then without what the
    // first sent.
    send_lock.lock();
    defer send_lock.unlock();

    const dsn = upload.Dsn.parse(job.dsn) catch return;
    const d = crash.defaultDir(a) catch return;
    const todo = pendingAuto(a) catch |err| {
        log.warn("crash-send: could not read the crash folder err={}", .{err});
        return;
    };
    var dir = std.fs.openDirAbsolute(d.path, .{}) catch return;
    defer dir.close();

    var sent: usize = 0;
    var failed: usize = 0;
    var skipped: usize = 0;
    for (todo) |p| {
        var attempt: u32 = 0;
        while (true) {
            const outcome = crash.send.sendOne(a, dir, dsn, p) catch |err|
                crash.send.Outcome{ .failed = @errorName(err) };
            switch (outcome) {
                .sent => |reply| {
                    sent += 1;
                    log.info("crash-send: sent {s} {s}", .{ p.stem, std.mem.trim(u8, reply, " \t\r\n") });
                },
                .skipped => |why| {
                    skipped += 1;
                    log.info("crash-send: skipped {s}: {s}", .{ p.stem, why });
                },
                .failed => |why| {
                    attempt += 1;
                    const wait = auto_send.backoffMs(attempt) orelse {
                        failed += 1;
                        log.warn("crash-send: FAILED {s} after {d} attempt(s), left for the next launch: {s}", .{ p.stem, attempt, why });
                        break;
                    };
                    log.info("crash-send: attempt {d} of {s} failed ({s}); retrying in {d} ms", .{ attempt, p.stem, why, wait });
                    std.Thread.sleep(@as(u64, wait) * std.time.ns_per_ms);
                    continue;
                },
            }
            break;
        }
    }
    log.info("crash-send: done sent={d} failed={d} skipped={d}", .{ sent, failed, skipped });
}
