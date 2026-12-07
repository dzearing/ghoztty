//! Sending one pending crash report (T4090, shared since T4103).
//!
//! `upload.zig` holds the pure pieces - the DSN, the pending set, the
//! multipart body, the scrubbers - and `upload.post` is the network call.
//! This file is the I/O around them for ONE report: read its files from the
//! crash directory, redact and scrub what leaves the machine, post it, and
//! write the `.sent` marker. Two callers use it the same way: the
//! `+crash-report --send` verb (`cli/crash_report.zig`) and the launch-time
//! background send (`apprt/win32/crash_auto_send.zig`), so what a user sends
//! by hand and what goes up on its own are byte for byte the same request.

const std = @import("std");
const Allocator = std.mem.Allocator;
const internal_os = @import("../os/main.zig");
const dir_mod = @import("dir.zig");
const upload = @import("upload.zig");
const minidump_redact = @import("minidump_redact.zig");
const windows_report = @import("windows_report.zig");

pub const Outcome = union(enum) {
    /// The collector's reply, which is also what the marker holds.
    sent: []const u8,
    failed: []const u8,
    /// Not sendable as it stands; left pending and named.
    skipped: []const u8,
};

/// Every file name in the crash directory, or none when it does not exist.
pub fn readNames(alloc: Allocator, crash_dir: *const dir_mod.Dir) ![]const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    var it = try crash_dir.iterator();
    defer it.deinit();
    while (try it.next()) |report| try names.append(alloc, try alloc.dupe(u8, report.name));
    return names.toOwnedSlice(alloc);
}

/// Send report `p` out of `dir` to `dsn`. Allocates from `alloc` freely: the
/// callers pass an arena. A transport error is returned; everything the
/// collector answered is an `Outcome`.
pub fn sendOne(alloc: Allocator, dir: std.fs.Dir, dsn: upload.Dsn, p: upload.Pending) !Outcome {
    var url_buf: [1024]u8 = undefined;
    var ct_buf: [128]u8 = undefined;
    var url: []const u8 = undefined;
    var content_type: []const u8 = undefined;
    var body: []const u8 = undefined;

    sw: switch (p.kind) {
        .envelope => {
            const name = try std.fmt.allocPrint(alloc, "{s}.ghosttycrash", .{p.stem});
            body = dir.readFileAlloc(alloc, name, upload.max_text_bytes) catch |err| switch (err) {
                error.FileTooBig => return .{ .skipped = "envelope larger than the upload cap" },
                else => |e| return e,
            };
            url = try dsn.envelopeUrl(&url_buf);
            content_type = "application/x-sentry-envelope";
        },
        .minidump => {
            // T4113: a Report a Problem report has no dump by design and goes
            // up as an event envelope instead.
            if (!p.has_dump and p.has_text) feedback: {
                const text_name = try std.fmt.allocPrint(alloc, "{s}.txt", .{p.stem});
                const raw = dir.readFileAlloc(alloc, text_name, upload.max_text_bytes) catch break :feedback;
                if (windows_report.Kind.parse(upload.reportField(raw, "kind")) != .feedback) break :feedback;
                body = try feedbackBody(alloc, dir, p, text_name, raw);
                url = try dsn.envelopeUrl(&url_buf);
                content_type = "application/x-sentry-envelope";
                break :sw;
            }
            // The minidump endpoint needs a dump. A text-only report (its
            // dump was skipped at crash time) stays pending and is named.
            if (!p.has_dump) return .{ .skipped = "no minidump beside the text report" };
            const dump_name = try std.fmt.allocPrint(alloc, "{s}.dmp", .{p.stem});
            const dump = dir.readFileAlloc(alloc, dump_name, upload.max_dump_bytes) catch |err| switch (err) {
                error.FileTooBig => return .{ .skipped = "minidump larger than the upload cap" },
                else => |e| return e,
            };
            const text_name = try std.fmt.allocPrint(alloc, "{s}.txt", .{p.stem});
            const raw_text: ?[]const u8 = if (p.has_text)
                dir.readFileAlloc(alloc, text_name, upload.max_text_bytes) catch null
            else
                null;
            const log_name = try std.fmt.allocPrint(alloc, "{s}.log", .{p.stem});
            const raw_log: ?[]const u8 = if (p.has_log)
                dir.readFileAlloc(alloc, log_name, upload.max_text_bytes) catch null
            else
                null;

            // T4102: the account name comes out of every path before any of
            // it leaves the machine. The files on disk keep it.
            const names = userNames(alloc);
            // Redacted again here, not only at crash time: a pending dump
            // from an older build carries the stacks (and the indirectly
            // referenced memory) it was written with.
            _ = minidump_redact.redact(dump) catch
                return .{ .skipped = "the minidump could not be redacted, so it is not sent" };
            _ = upload.scrubDumpPaths(dump, names.slice());
            const text: ?[]const u8 = if (raw_text) |t| try upload.scrubText(alloc, t, names.slice()) else null;
            const log_tail: ?[]const u8 = if (raw_log) |l| try upload.scrubText(alloc, l, names.slice()) else null;

            var rel_buf: [128]u8 = undefined;
            const release: ?[]const u8 = if (text) |t| r: {
                const build = upload.reportField(t, "build") orelse break :r null;
                break :r upload.releaseName(&rel_buf, build) catch null;
            } else null;

            var b_buf: [40]u8 = undefined;
            const b = upload.boundary(&b_buf, &.{ dump, text orelse "", log_tail orelse "" });
            var aw: std.Io.Writer.Allocating = .init(alloc);
            try upload.writeMinidumpBody(&aw.writer, b, .{
                .dump = dump,
                .dump_name = dump_name,
                .text = text,
                .text_name = text_name,
                .log = log_tail,
                .log_name = log_name,
                .release = release,
                .mode = if (text) |t| upload.reportField(t, "mode") else null,
                // T4104: a freeze-watchdog report says `kind=hang`; the tag
                // is one of two fixed words, never the report's own bytes.
                .report_kind = @tagName(windows_report.Kind.parse(
                    if (text) |t| upload.reportField(t, "kind") else null,
                )),
            });
            body = aw.written();
            url = try dsn.minidumpUrl(&url_buf);
            content_type = try upload.contentType(&ct_buf, b);
        },
    }

    const resp = try upload.post(alloc, url, content_type, body);
    if (resp.status < 200 or resp.status >= 300) {
        return .{ .failed = try std.fmt.allocPrint(alloc, "collector answered HTTP {d} {s}", .{
            resp.status, std.mem.trim(u8, resp.body, " \t\r\n"),
        }) };
    }

    const marker = try std.fmt.allocPrint(alloc, "{s}{s}", .{ p.stem, upload.sent_suffix });
    const stamp = std.time.timestamp();
    const content = try std.fmt.allocPrint(alloc, "sent={d}\nstatus={d}\nreply={s}\n", .{
        stamp, resp.status, std.mem.trim(u8, resp.body, " \t\r\n"),
    });
    try dir.writeFile(.{ .sub_path = marker, .data = content });
    return .{ .sent = resp.body };
}

/// The envelope for problem report `p` (T4113): its text report `raw` and
/// log tail, scrubbed of the account name exactly as a crash's are, under a
/// fresh event id.
fn feedbackBody(alloc: Allocator, dir: std.fs.Dir, p: upload.Pending, text_name: []const u8, raw: []const u8) ![]const u8 {
    const names = userNames(alloc);
    const text = try upload.scrubText(alloc, raw, names.slice());
    const log_name = try std.fmt.allocPrint(alloc, "{s}.log", .{p.stem});
    const log_tail: ?[]const u8 = if (p.has_log)
        if (dir.readFileAlloc(alloc, log_name, upload.max_text_bytes) catch null) |l|
            try upload.scrubText(alloc, l, names.slice())
        else
            null
    else
        null;
    var rel_buf: [128]u8 = undefined;
    const release: ?[]const u8 = if (upload.reportField(text, "build")) |b|
        upload.releaseName(&rel_buf, b) catch null
    else
        null;
    var id_buf: [32]u8 = undefined;
    var aw: std.Io.Writer.Allocating = .init(alloc);
    try upload.writeFeedbackEnvelope(alloc, &aw.writer, .{
        .event_id = upload.eventId(&id_buf),
        .note = upload.reportField(text, "note"),
        .time = upload.reportField(text, "time"),
        .release = release,
        .mode = upload.reportField(text, "mode"),
        .text = text,
        .text_name = text_name,
        .log = log_tail,
        .log_name = log_name,
    });
    return aw.written();
}

/// Leave a `.declined` marker beside report `stem` (T4103's "Don't send").
pub fn decline(dir: std.fs.Dir, stem: []const u8) !void {
    var buf: [512]u8 = undefined;
    const marker = try std.fmt.bufPrint(&buf, "{s}{s}", .{ stem, upload.declined_suffix });
    var line: [64]u8 = undefined;
    const content = try std.fmt.bufPrint(&line, "declined={d}\n", .{std.time.timestamp()});
    try dir.writeFile(.{ .sub_path = marker, .data = content });
}

/// The account names `upload.scrubText` / `scrubDumpPaths` take out (T4102):
/// the login name and the home folder's name, on either platform.
pub fn userNames(alloc: Allocator) upload.Names {
    const keys_login = [_][]const u8{ "USERNAME", "USER" };
    const keys_home = [_][]const u8{ "USERPROFILE", "HOME" };
    var logins: [keys_login.len]?[]const u8 = undefined;
    var homes: [keys_home.len]?[]const u8 = undefined;
    for (keys_login, 0..) |k, i| logins[i] = if (internal_os.getenv(alloc, k) catch null) |e| e.value else null;
    for (keys_home, 0..) |k, i| homes[i] = if (internal_os.getenv(alloc, k) catch null) |e| e.value else null;
    return upload.userNames(&logins, &homes);
}
