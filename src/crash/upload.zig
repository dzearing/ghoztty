//! Crash report upload (T4090): the half of the crash pipeline that gets a
//! report OFF the machine it happened on.
//!
//! `windows.zig` (T1355/T2244) writes `<stamp>-<pid>.txt` + `.dmp` into the
//! crash directory and the Mac's Sentry handler writes `<uuid>.ghosttycrash`
//! envelopes there, and until this module nothing ever read them anywhere but
//! on the box that crashed - so a crash on any machine but the developer's
//! was invisible. The collector is Sentry, reached without its SDK:
//!
//!   minidump (Windows)  multipart POST to `/api/<project>/minidump/`, the
//!                       dump as `upload_file_minidump`, the text report as
//!                       an attachment, release and tags as `sentry[...]`
//!                       form fields
//!   envelope (macOS)    the envelope file as written, POSTed to
//!                       `/api/<project>/envelope/`
//!
//! Both endpoints authenticate with the DSN's PUBLIC key in the query string
//! (`sentry_key=`), which Sentry designs to be shipped inside a client. So the
//! one configuration value is a DSN, and any server that speaks those two
//! endpoints - Sentry, a self-hosted Sentry, or the harness's loopback fake -
//! is a collector.
//!
//! A report that went up gets a `<stem>.sent` marker beside it carrying the
//! collector's reply, so it is never sent twice and `+crash-report` can say
//! which ones left the machine. A report that did not go up stays pending and
//! is retried on the next send; nothing is ever deleted here.
//!
//! The pure parts (DSN parsing, URLs, pending-set computation, the multipart
//! body, the report-field reader) take no I/O and are tested in the `none`
//! lane. `post` is the one function that touches the network.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

/// The environment variable that names the collector when no `--dsn` is
/// given. Until a project DSN is baked in (`default_dsn`), this is the only
/// way a send has anywhere to go.
pub const dsn_env = "GHOZTTY_CRASH_DSN";

/// The collector a shipping build sends to when nothing overrides it. Empty
/// until the project exists: an empty DSN means "not configured", and a send
/// then says so and leaves every report pending rather than dropping it.
pub const default_dsn = "";

/// A dump larger than this is not uploaded (it is named as skipped). The
/// minidumps `windows.zig` writes are a few MB; this bounds a pathological
/// one, and Sentry refuses far smaller bodies than a full-memory dump.
pub const max_dump_bytes: usize = 64 * 1024 * 1024;

/// The text report and an envelope are both small; this bounds a corrupt one.
pub const max_text_bytes: usize = 1024 * 1024;

/// How long a send waits on a silent collector, per socket read or write.
pub const io_timeout_ms: u32 = 30_000;

/// The suffix of the marker a successful upload leaves beside a report.
pub const sent_suffix = ".sent";

pub const Dsn = struct {
    scheme: []const u8,
    public_key: []const u8,
    /// `host` or `host:port`.
    host: []const u8,
    /// Any path prefix before the project id, without its trailing slash:
    /// `""` for `https://k@o1.ingest.sentry.io/42`, `/sentry` for a
    /// self-hosted `https://k@example.com/sentry/42`.
    path: []const u8,
    project: []const u8,

    pub const Error = error{InvalidDsn};

    /// `{scheme}://{public_key}[:{secret}]@{host}{path}/{project}`. The
    /// legacy secret, when present, is ignored: it is never needed to send.
    pub fn parse(s: []const u8) Error!Dsn {
        const trimmed = std.mem.trim(u8, s, " \t\r\n");
        const sep = std.mem.indexOf(u8, trimmed, "://") orelse return error.InvalidDsn;
        const scheme = trimmed[0..sep];
        if (!std.mem.eql(u8, scheme, "https") and !std.mem.eql(u8, scheme, "http"))
            return error.InvalidDsn;
        const rest = trimmed[sep + 3 ..];
        for (rest) |c| if (c <= ' ' or c == '?' or c == '#' or c == 0x7F) return error.InvalidDsn;

        const at = std.mem.lastIndexOfScalar(u8, rest, '@') orelse return error.InvalidDsn;
        const userinfo = rest[0..at];
        const key = if (std.mem.indexOfScalar(u8, userinfo, ':')) |c| userinfo[0..c] else userinfo;
        if (key.len == 0) return error.InvalidDsn;

        const location = rest[at + 1 ..];
        const slash = std.mem.indexOfScalar(u8, location, '/') orelse return error.InvalidDsn;
        const host = location[0..slash];
        if (host.len == 0) return error.InvalidDsn;

        var tail = location[slash..];
        while (tail.len > 1 and tail[tail.len - 1] == '/') tail = tail[0 .. tail.len - 1];
        const last = std.mem.lastIndexOfScalar(u8, tail, '/').?;
        const project = tail[last + 1 ..];
        if (project.len == 0) return error.InvalidDsn;
        for (project) |c| if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') return error.InvalidDsn;

        return .{
            .scheme = scheme,
            .public_key = key,
            .host = host,
            .path = tail[0..last],
            .project = project,
        };
    }

    pub fn minidumpUrl(self: Dsn, buf: []u8) error{NoSpaceLeft}![]const u8 {
        return self.url(buf, "minidump");
    }

    pub fn envelopeUrl(self: Dsn, buf: []u8) error{NoSpaceLeft}![]const u8 {
        return self.url(buf, "envelope");
    }

    fn url(self: Dsn, buf: []u8, endpoint: []const u8) error{NoSpaceLeft}![]const u8 {
        return std.fmt.bufPrint(buf, "{s}://{s}{s}/api/{s}/{s}/?sentry_key={s}", .{
            self.scheme, self.host, self.path, self.project, endpoint, self.public_key,
        });
    }
};

/// Which DSN a send uses: the explicit one, else the environment's, else the
/// built-in default. Returns null when none of them is set (or all are
/// blank), which is "not configured", never an error.
pub fn resolveDsn(explicit: ?[]const u8, env: ?[]const u8) ?[]const u8 {
    inline for (.{ explicit, env, @as(?[]const u8, default_dsn) }) |candidate| {
        if (candidate) |c| {
            const t = std.mem.trim(u8, c, " \t\r\n");
            if (t.len > 0) return t;
        }
    }
    return null;
}

pub const Kind = enum {
    /// A Windows report: `<stem>.dmp`, normally with `<stem>.txt` beside it.
    minidump,
    /// A Mac Sentry envelope: `<stem>.ghosttycrash`.
    envelope,
};

pub const Pending = struct {
    stem: []const u8,
    kind: Kind,
    /// Windows only: whether the `.dmp` / `.txt` halves exist.
    has_dump: bool = false,
    has_text: bool = false,
};

/// The stem of a crash-dir file name and what it is, or null for a file that
/// is not part of a report.
pub const Classified = struct {
    stem: []const u8,
    what: enum { dump, text, envelope, sent },
};

pub fn classify(name: []const u8) ?Classified {
    const table = .{
        .{ ".dmp", .dump },
        .{ ".txt", .text },
        .{ ".ghosttycrash", .envelope },
        .{ sent_suffix, .sent },
    };
    inline for (table) |row| {
        if (name.len > row[0].len and std.ascii.endsWithIgnoreCase(name, row[0]))
            return .{ .stem = name[0 .. name.len - row[0].len], .what = row[1] };
    }
    return null;
}

/// The reports among `names` (one crash directory's file names) that have
/// not been sent, oldest stem first. The stems are slices of `names`; the
/// returned slice is owned by the caller.
///
/// A text report with no dump beside it (the dump was skipped: loader lock
/// held, dbghelp missing) is still returned, with `has_dump = false`, so the
/// caller can name it rather than lose it.
pub fn pending(alloc: Allocator, names: []const []const u8) Allocator.Error![]Pending {
    var by_stem: std.StringArrayHashMapUnmanaged(struct { p: Pending, sent: bool }) = .empty;
    defer by_stem.deinit(alloc);

    for (names) |name| {
        const c = classify(name) orelse continue;
        const gop = try by_stem.getOrPut(alloc, c.stem);
        if (!gop.found_existing) gop.value_ptr.* = .{
            .p = .{ .stem = c.stem, .kind = .minidump },
            .sent = false,
        };
        const v = gop.value_ptr;
        switch (c.what) {
            .dump => v.p.has_dump = true,
            .text => v.p.has_text = true,
            .envelope => v.p.kind = .envelope,
            .sent => v.sent = true,
        }
    }

    var out: std.ArrayList(Pending) = .empty;
    errdefer out.deinit(alloc);
    for (by_stem.values()) |v| {
        if (v.sent) continue;
        // A bare marker with no report beside it is nothing to send.
        if (v.p.kind == .minidump and !v.p.has_dump and !v.p.has_text) continue;
        try out.append(alloc, v.p);
    }
    std.mem.sort(Pending, out.items, {}, struct {
        fn lt(_: void, a: Pending, b: Pending) bool {
            return std.mem.lessThan(u8, a.stem, b.stem);
        }
    }.lt);
    return out.toOwnedSlice(alloc);
}

/// Whether `stem` has a sent marker among `names`.
pub fn isSent(names: []const []const u8, stem: []const u8) bool {
    for (names) |name| {
        const c = classify(name) orelse continue;
        if (c.what == .sent and std.mem.eql(u8, c.stem, stem)) return true;
    }
    return false;
}

/// The value of one `key=value` line of a Windows text report
/// (`windows_report.format`), or null when the report has no such line.
pub fn reportField(text: []const u8, key: []const u8) ?[]const u8 {
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trimRight(u8, raw, "\r");
        if (line.len > key.len and line[key.len] == '=' and std.mem.startsWith(u8, line, key))
            return line[key.len + 1 ..];
    }
    return null;
}

/// The Sentry release name for a report from build `build`. One prefix for
/// every Windows build so Sentry groups a crash across releases and can say
/// which release it first and last appeared in.
pub fn releaseName(buf: []u8, build: []const u8) error{NoSpaceLeft}![]const u8 {
    return std.fmt.bufPrint(buf, "ghoztty-windows@{s}", .{build});
}

/// Everything the minidump upload carries.
pub const Minidump = struct {
    dump: []const u8,
    dump_name: []const u8,
    /// The text report, sent as an attachment so the collector shows the
    /// same lines a person reads on the box.
    text: ?[]const u8 = null,
    text_name: []const u8 = "report.txt",
    /// `ghoztty-windows@<build>`, from the report's own `build=` line: the
    /// version that crashed, not the version sending it.
    release: ?[]const u8 = null,
    /// The report's `mode=` line (ReleaseFast, Debug, ...).
    mode: ?[]const u8 = null,
    /// `crash` for a fault or panic; `hang` for a freeze-watchdog dump.
    report_kind: []const u8 = "crash",
};

/// A multipart boundary that appears in none of `parts`. Random so a dump
/// cannot be crafted to contain it; re-drawn on the (astronomically rare)
/// collision rather than trusted.
pub fn boundary(buf: *[40]u8, parts: []const []const u8) []const u8 {
    while (true) {
        var raw: [16]u8 = undefined;
        std.crypto.random.bytes(&raw);
        const hex = std.fmt.bytesToHex(raw, .lower);
        @memcpy(buf[0..8], "ghoztty-");
        @memcpy(buf[8..40], &hex);
        const b: []const u8 = buf;
        for (parts) |p| {
            if (std.mem.indexOf(u8, p, b) != null) break;
        } else return b;
    }
}

pub fn contentType(buf: []u8, b: []const u8) error{NoSpaceLeft}![]const u8 {
    return std.fmt.bufPrint(buf, "multipart/form-data; boundary={s}", .{b});
}

/// Writes the multipart/form-data body of a minidump upload.
pub fn writeMinidumpBody(w: *std.Io.Writer, b: []const u8, m: Minidump) std.Io.Writer.Error!void {
    if (m.release) |r| try field(w, b, "sentry[release]", r);
    try field(w, b, "sentry[platform]", "native");
    try field(w, b, "sentry[tags][os]", "windows");
    try field(w, b, "sentry[tags][report_kind]", m.report_kind);
    if (m.mode) |mode| try field(w, b, "sentry[tags][build_mode]", mode);
    try file(w, b, "upload_file_minidump", m.dump_name, "application/octet-stream", m.dump);
    if (m.text) |t| try file(w, b, "report", m.text_name, "text/plain", t);
    try w.print("--{s}--\r\n", .{b});
}

fn field(w: *std.Io.Writer, b: []const u8, name: []const u8, value: []const u8) std.Io.Writer.Error!void {
    try w.print("--{s}\r\nContent-Disposition: form-data; name=\"{s}\"\r\n\r\n", .{ b, name });
    try writeHeaderSafe(w, value);
    try w.writeAll("\r\n");
}

fn file(
    w: *std.Io.Writer,
    b: []const u8,
    name: []const u8,
    filename: []const u8,
    ctype: []const u8,
    data: []const u8,
) std.Io.Writer.Error!void {
    try w.print("--{s}\r\nContent-Disposition: form-data; name=\"{s}\"; filename=\"", .{ b, name });
    try writeHeaderSafe(w, filename);
    try w.print("\"\r\nContent-Type: {s}\r\n\r\n", .{ctype});
    try w.writeAll(data);
    try w.writeAll("\r\n");
}

/// A form value or file name is written on one line with no quote, so a
/// report line cannot end a header or open a new part.
fn writeHeaderSafe(w: *std.Io.Writer, s: []const u8) std.Io.Writer.Error!void {
    for (s) |c| try w.writeByte(if (c < 0x20 or c == '"' or c == 0x7F) '_' else c);
}

pub const Response = struct {
    status: u16,
    /// The collector's reply (Sentry answers `{"id":"<event id>"}`), capped.
    body: []u8,
};

/// POSTs `body` to `url`. The only network I/O in this module.
pub fn post(
    alloc: Allocator,
    url: []const u8,
    content_type: []const u8,
    body: []const u8,
) !Response {
    var client: std.http.Client = .{ .allocator = alloc };
    defer client.deinit();

    const uri = try std.Uri.parse(url);
    var req = try client.request(.POST, uri, .{
        .keep_alive = false,
        .redirect_behavior = .unhandled,
        .headers = .{
            .accept_encoding = .{ .override = "identity" },
            .user_agent = .{ .override = "ghoztty-crash-report/1" },
            .content_type = .{ .override = content_type },
        },
    });
    defer req.deinit();
    if (req.connection) |c| setIoTimeout(c.stream_reader.getStream().handle);

    try req.sendBodyComplete(@constCast(body));
    var resp = try req.receiveHead(&.{});
    const status: u16 = @intFromEnum(resp.head.status);
    var transfer: [64]u8 = undefined;
    const rd = resp.reader(&transfer);
    const reply = rd.allocRemaining(alloc, .limited(4096)) catch |err| switch (err) {
        error.StreamTooLong => try alloc.dupe(u8, "(reply too long)"),
        else => try alloc.dupe(u8, ""),
    };
    return .{ .status = status, .body = reply };
}

fn setIoTimeout(handle: std.net.Stream.Handle) void {
    const ms = io_timeout_ms;
    if (builtin.os.tag == .windows) {
        const ws2 = std.os.windows.ws2_32;
        // Not in zig's ws2_32 bindings.
        const SOL_SOCKET: i32 = 0xffff;
        const SO_SNDTIMEO: i32 = 0x1005;
        const SO_RCVTIMEO: i32 = 0x1006;
        const v: u32 = ms;
        _ = ws2.setsockopt(handle, SOL_SOCKET, SO_RCVTIMEO, std.mem.asBytes(&v), @sizeOf(u32));
        _ = ws2.setsockopt(handle, SOL_SOCKET, SO_SNDTIMEO, std.mem.asBytes(&v), @sizeOf(u32));
    } else {
        const posix = std.posix;
        const tv: posix.timeval = .{ .sec = @intCast(ms / 1000), .usec = @intCast((ms % 1000) * 1000) };
        posix.setsockopt(handle, posix.SOL.SOCKET, posix.SO.RCVTIMEO, std.mem.asBytes(&tv)) catch {};
        posix.setsockopt(handle, posix.SOL.SOCKET, posix.SO.SNDTIMEO, std.mem.asBytes(&tv)) catch {};
    }
}

// --- Tests -------------------------------------------------------------------

const testing = std.testing;

test "T4090 Dsn.parse reads a sentry.io DSN and builds both endpoint urls" {
    const d = try Dsn.parse("https://abc123@o42.ingest.sentry.io/4507");
    try testing.expectEqualStrings("https", d.scheme);
    try testing.expectEqualStrings("abc123", d.public_key);
    try testing.expectEqualStrings("o42.ingest.sentry.io", d.host);
    try testing.expectEqualStrings("", d.path);
    try testing.expectEqualStrings("4507", d.project);
    var buf: [256]u8 = undefined;
    try testing.expectEqualStrings(
        "https://o42.ingest.sentry.io/api/4507/minidump/?sentry_key=abc123",
        try d.minidumpUrl(&buf),
    );
    try testing.expectEqualStrings(
        "https://o42.ingest.sentry.io/api/4507/envelope/?sentry_key=abc123",
        try d.envelopeUrl(&buf),
    );
}

test "T4090 Dsn.parse keeps a port and a path prefix and drops a legacy secret" {
    const d = try Dsn.parse("http://pub:secret@127.0.0.1:8123/sentry/7/");
    try testing.expectEqualStrings("pub", d.public_key);
    try testing.expectEqualStrings("127.0.0.1:8123", d.host);
    try testing.expectEqualStrings("/sentry", d.path);
    try testing.expectEqualStrings("7", d.project);
    var buf: [256]u8 = undefined;
    try testing.expectEqualStrings(
        "http://127.0.0.1:8123/sentry/api/7/minidump/?sentry_key=pub",
        try d.minidumpUrl(&buf),
    );
}

test "T4090 Dsn.parse refuses what is not a DSN" {
    const bad = [_][]const u8{
        "",
        "abc@host/1",
        "ftp://k@host/1",
        "https://host/1",
        "https://@host/1",
        "https://k@/1",
        "https://k@host",
        "https://k@host/",
        "https://k@host/1?x=y",
        "https://k@ho st/1",
        "https://k@host/a.b",
    };
    for (bad) |s| try testing.expectError(error.InvalidDsn, Dsn.parse(s));
}

test "T4090 resolveDsn prefers explicit, then env, and treats blank as unset" {
    try testing.expectEqualStrings("https://a@h/1", resolveDsn("https://a@h/1", "https://b@h/2").?);
    try testing.expectEqualStrings("https://b@h/2", resolveDsn(null, "https://b@h/2").?);
    try testing.expectEqualStrings("https://b@h/2", resolveDsn("  ", " https://b@h/2\n").?);
    if (default_dsn.len == 0) try testing.expect(resolveDsn(null, null) == null);
}

test "T4090 pending pairs a dump with its text and skips sent and foreign files" {
    const names = [_][]const u8{
        "20261204T125900Z-77.txt",
        "20261202T222300Z-12.dmp",
        "20261202T222300Z-12.txt",
        "20261204T125900Z-77.dmp",
        "20261204T125900Z-77.sent",
        "20261203T010101Z-5.txt",
        "notes.md",
        "abcd-uuid.ghosttycrash",
        "orphan.sent",
    };
    const p = try pending(testing.allocator, &names);
    defer testing.allocator.free(p);
    try testing.expectEqual(@as(usize, 3), p.len);
    try testing.expectEqualStrings("20261202T222300Z-12", p[0].stem);
    try testing.expectEqual(Kind.minidump, p[0].kind);
    try testing.expect(p[0].has_dump and p[0].has_text);
    // A text report whose dump was skipped is still pending, and says so.
    try testing.expectEqualStrings("20261203T010101Z-5", p[1].stem);
    try testing.expect(!p[1].has_dump and p[1].has_text);
    try testing.expectEqualStrings("abcd-uuid", p[2].stem);
    try testing.expectEqual(Kind.envelope, p[2].kind);

    try testing.expect(isSent(&names, "20261204T125900Z-77"));
    try testing.expect(!isSent(&names, "20261202T222300Z-12"));
}

test "T4090 reportField reads the windows_report lines" {
    const text = "Ghoztty crash report\r\nbuild=1.57.8\r\nmode=ReleaseFast\r\ntime=t\r\ncode=0xC0000005 (access violation)\r\n";
    try testing.expectEqualStrings("1.57.8", reportField(text, "build").?);
    try testing.expectEqualStrings("ReleaseFast", reportField(text, "mode").?);
    try testing.expect(reportField(text, "bui") == null);
    try testing.expect(reportField(text, "module") == null);
}

test "T4090 the minidump body carries the dump, the report and the release" {
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    const dump = "MDMP\x93\xa7\x00\x00binary";
    try writeMinidumpBody(&aw.writer, "BOUND", .{
        .dump = dump,
        .dump_name = "x.dmp",
        .text = "build=1.57.8\r\n",
        .text_name = "x.txt",
        .release = "ghoztty-windows@1.57.8",
        .mode = "ReleaseFast",
    });
    const body = aw.written();
    try testing.expect(std.mem.startsWith(u8, body, "--BOUND\r\n"));
    try testing.expect(std.mem.endsWith(u8, body, "\r\n--BOUND--\r\n"));
    try testing.expect(std.mem.indexOf(u8, body, "name=\"sentry[release]\"\r\n\r\nghoztty-windows@1.57.8\r\n") != null);
    try testing.expect(std.mem.indexOf(u8, body, "name=\"sentry[tags][build_mode]\"\r\n\r\nReleaseFast\r\n") != null);
    try testing.expect(std.mem.indexOf(u8, body, "name=\"sentry[tags][report_kind]\"\r\n\r\ncrash\r\n") != null);
    try testing.expect(std.mem.indexOf(u8, body, "name=\"upload_file_minidump\"; filename=\"x.dmp\"\r\nContent-Type: application/octet-stream\r\n\r\n" ++ dump ++ "\r\n") != null);
    try testing.expect(std.mem.indexOf(u8, body, "name=\"report\"; filename=\"x.txt\"\r\nContent-Type: text/plain\r\n\r\nbuild=1.57.8\r\n\r\n") != null);
}

test "T4090 a form value cannot break out of its header line" {
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    try writeMinidumpBody(&aw.writer, "B", .{
        .dump = "d",
        .dump_name = "a\"b\r\nc.dmp",
        .release = "r\r\n--B\r\nx",
    });
    const body = aw.written();
    try testing.expect(std.mem.indexOf(u8, body, "filename=\"a_b__c.dmp\"") != null);
    try testing.expect(std.mem.indexOf(u8, body, "r__--B__x\r\n") != null);
}

test "T4090 boundary never occurs in the parts" {
    var buf: [40]u8 = undefined;
    const b = boundary(&buf, &.{ "MDMP", "text" });
    try testing.expectEqual(@as(usize, 40), b.len);
    try testing.expect(std.mem.startsWith(u8, b, "ghoztty-"));
    var ct: [80]u8 = undefined;
    try testing.expect(std.mem.endsWith(u8, try contentType(&ct, b), b));
}

test "T4090 releaseName" {
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("ghoztty-windows@1.57.16", try releaseName(&buf, "1.57.16"));
}
