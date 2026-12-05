const std = @import("std");
const Allocator = std.mem.Allocator;
const args = @import("args.zig");
const diagnostics = @import("diagnostics.zig");
const Action = @import("ghostty.zig").Action;
const Config = @import("../config.zig").Config;
const crash = @import("../crash/main.zig");
const internal_os = @import("../os/main.zig");

const upload = crash.upload;
const send = crash.send;
const readNames = send.readNames;
const Outcome = send.Outcome;
const sendOne = send.sendOne;

pub const Options = struct {
    /// Send every report that has not been sent yet to the crash collector,
    /// instead of listing them. A report that goes up gets a `.sent` marker
    /// beside it and is never sent twice; one that fails stays pending and
    /// is retried by the next `--send`.
    send: bool = false,

    /// The collector, as a Sentry DSN
    /// (`https://<public key>@<host>/<project>`). Defaults to
    /// `$GHOZTTY_CRASH_DSN`. With neither set, `--send` uploads nothing,
    /// names the reports it left pending, and exits 3.
    dsn: ?[:0]const u8 = null,

    _arena: ?std.heap.ArenaAllocator = null,
    _diagnostics: diagnostics.DiagnosticList = .{},

    pub fn deinit(self: *Options) void {
        if (self._arena) |arena| arena.deinit();
        self.* = undefined;
    }

    /// Enables "-h" and "--help" to work.
    pub fn help(self: Options) !void {
        _ = self;
        return Action.help_error;
    }
};

/// The `crash-report` command is used to inspect and send crash reports.
///
/// When executed without any arguments, this will list existing crash
/// reports, newest first, marking the ones that have already been sent.
///
/// With `--send`, every report that has not been sent is uploaded to the
/// crash collector named by `--dsn` or `$GHOZTTY_CRASH_DSN`: a Windows
/// minidump with its text report and log tail, or a macOS crash envelope.
/// Before a Windows report goes up, the minidump is redacted (stack memory
/// and registers keep only what a stack trace needs, so no terminal text
/// leaves the machine) and the account name is taken out of every path in
/// it, the report and the log tail; the files on disk are left as they were.
/// Nothing is ever deleted. Exit codes: 0 everything pending was sent (or nothing was
/// pending), 1 at least one report failed to send, 3 no collector is
/// configured and reports are waiting.
pub fn run(alloc_gpa: Allocator) !u8 {
    // Use an arena for the whole command to avoid manual memory management.
    var arena = std.heap.ArenaAllocator.init(alloc_gpa);
    defer arena.deinit();
    const alloc = arena.allocator();

    var opts: Options = .{};
    defer opts.deinit();

    {
        var iter = try args.argsIterator(alloc_gpa);
        defer iter.deinit();
        try args.parse(Options, alloc_gpa, &opts, &iter);
    }

    if (args.reportCliDiagnosticsStderr(Options, &opts, "+crash-report", null)) return 1;

    var buffer: [1024]u8 = undefined;
    var stdout_file: std.fs.File = .stdout();
    var stdout_writer = stdout_file.writer(&buffer);
    const stdout = &stdout_writer.interface;

    const result = if (opts.send)
        runSend(alloc, &opts, stdout)
    else
        runInner(alloc, &stdout_file, stdout);
    stdout.flush() catch {};
    return result;
}


fn runInner(
    alloc: Allocator,
    stdout_file: *std.fs.File,
    stdout: *std.Io.Writer,
) !u8 {
    const crash_dir = try crash.defaultDir(alloc);
    const names = try readNames(alloc, &crash_dir);

    var reports: std.ArrayList(crash.Report) = .empty;
    errdefer reports.deinit(alloc);

    var it = try crash_dir.iterator();
    defer it.deinit();
    while (try it.next()) |report| {
        // A sent marker is bookkeeping, not a report.
        if (upload.classify(report.name)) |c| if (c.what == .sent or c.what == .declined) continue;
        try reports.append(alloc, .{
            .name = try alloc.dupe(u8, report.name),
            .mtime = report.mtime,
        });
    }

    // If we have no reports, then we're done. If we have a tty then we
    // print a message, otherwise we do nothing.
    if (reports.items.len == 0) {
        if (std.posix.isatty(stdout_file.handle)) {
            try stdout.writeAll("No crash reports! 👻\n");
        }
        return 0;
    }

    std.mem.sort(crash.Report, reports.items, {}, lt);

    for (reports.items) |report| {
        var buf: [128]u8 = undefined;
        const now = std.time.nanoTimestamp();
        const diff = now - report.mtime;
        const since = if (diff <= 0) "now" else s: {
            const d = Config.Duration{ .duration = @intCast(diff) };
            break :s try std.fmt.bufPrint(&buf, "{f} ago", .{d.round(std.time.ns_per_s)});
        };
        const sent = if (upload.classify(report.name)) |c|
            upload.isSent(names, c.stem)
        else
            false;
        try stdout.print("{s} ({s}{s})\n", .{ report.name, since, if (sent) ", sent" else "" });
    }

    return 0;
}

fn runSend(alloc: Allocator, opts: *const Options, stdout: *std.Io.Writer) !u8 {
    const crash_dir = try crash.defaultDir(alloc);
    const names = try readNames(alloc, &crash_dir);
    const todo = try upload.pending(alloc, names);

    if (todo.len == 0) {
        try stdout.writeAll("crash-report: nothing to send\n");
        return 0;
    }

    const env = internal_os.getenv(alloc, upload.dsn_env) catch null;
    const dsn_text = upload.resolveDsn(
        if (opts.dsn) |d| d else null,
        if (env) |e| e.value else null,
    ) orelse {
        try stdout.print(
            "crash-report: NOT CONFIGURED - no collector (pass --dsn or set {s}); {d} report(s) left pending:\n",
            .{ upload.dsn_env, todo.len },
        );
        for (todo) |p| try stdout.print("  pending {s}\n", .{p.stem});
        return 3;
    };
    const dsn = upload.Dsn.parse(dsn_text) catch {
        try stdout.writeAll("crash-report: the collector DSN is not a valid Sentry DSN (https://<key>@<host>/<project>)\n");
        return 1;
    };

    var dir = try std.fs.openDirAbsolute(crash_dir.path, .{});
    defer dir.close();

    var sent: usize = 0;
    var failed: usize = 0;
    for (todo) |p| {
        const outcome = sendOne(alloc, dir, dsn, p) catch |err| Outcome{ .failed = @errorName(err) };
        switch (outcome) {
            .sent => |reply| {
                sent += 1;
                try stdout.print("sent {s} {s}\n", .{ p.stem, std.mem.trim(u8, reply, " \t\r\n") });
            },
            .failed => |why| {
                failed += 1;
                try stdout.print("FAILED {s}: {s}\n", .{ p.stem, why });
            },
            .skipped => |why| try stdout.print("skipped {s}: {s}\n", .{ p.stem, why }),
        }
    }
    try stdout.print("crash-report: {d} sent, {d} failed, {d} pending\n", .{ sent, failed, todo.len - sent });
    return if (failed > 0) 1 else 0;
}

fn lt(_: void, lhs: crash.Report, rhs: crash.Report) bool {
    return lhs.mtime > rhs.mtime;
}
