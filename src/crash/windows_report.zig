//! The text half of the Windows crash report (T1355): the file names and
//! the report body, as pure functions over caller-owned buffers.
//!
//! `windows.zig` calls these from inside an unhandled-exception filter,
//! where allocating or taking a lock is how a diagnostic becomes a second
//! crash, so nothing here allocates: every function writes into a slice it
//! was handed and returns the part it used. They live apart from the Win32
//! half so their tests run in the `none` lane on every platform.

const std = @import("std");

/// Everything the report says, gathered by the filter before formatting.
pub const Fields = struct {
    /// A crash (fault or panic) or a hang the in-process freeze watchdog
    /// caught (T4104). A hang report is written while the process is still
    /// alive, so it has no exception: its `thread` is the GUI thread that
    /// stopped answering and `hung_ms` says for how long.
    kind: Kind = .crash,
    /// Hang reports only: how long the GUI thread had not answered when the
    /// report was written.
    hung_ms: ?u64 = null,
    /// Problem reports only (T4113): what the user typed into Report a
    /// Problem, on one line and capped at `note_max` bytes.
    note: ?[]const u8 = null,
    build: []const u8,
    mode: []const u8,
    /// ISO-8601 UTC, e.g. `2026-10-24T23:45:12.123Z`.
    time: []const u8,
    pid: u32,
    thread: u32,
    /// Which of Ghoztty's threads crashed (`main`, `renderer`, `io`), when
    /// the crashing thread said (T2244). Null for a thread nobody named.
    thread_kind: ?[]const u8 = null,
    code: u32,
    /// The panic message, for a `code_panic` report (T2244). Written on one
    /// line: CR/LF and other control bytes become spaces, and it is capped
    /// at `message_max` bytes so a huge message cannot push the rest of the
    /// report out of the fixed buffer.
    message: ?[]const u8 = null,
    address: usize,
    /// Full path of the module the faulting address is in, when it could be
    /// resolved. Null when the lookup was skipped (loader lock held) or
    /// failed (the address is not inside any loaded image).
    module: ?[]const u8 = null,
    module_base: usize = 0,
    /// Only for an access violation: what the faulting instruction tried.
    access: ?Access = null,
    dump: Dump,

    // --- Context (T4102): what a collector needs to group and reproduce a
    // crash from a machine nobody here can look at. Every one is optional;
    // a value nobody could read is left out rather than guessed.

    /// The git commit the build was made from (`build_config.version.build`).
    commit: ?[]const u8 = null,
    /// `tip` or `stable` (`build_config.release_channel`).
    channel: ?[]const u8 = null,
    /// `10.0.26100`, from RtlGetVersion (which, unlike GetVersionEx, does not
    /// lie to an unmanifested caller).
    os_build: ?[]const u8 = null,
    /// Milliseconds since the crash handler was installed, i.e. since the
    /// process started.
    uptime_ms: ?u64 = null,
    /// How many monitors the desktop has, and the system DPI.
    monitors: ?u32 = null,
    dpi: ?u32 = null,
    /// What the OpenGL context said about itself when it loaded
    /// (`renderer/gl_report.zig`): the GPU, its vendor, and the GL version
    /// string - which is where Windows drivers spell their driver version
    /// ("4.6.0 NVIDIA 566.36", "4.6.0 - Build 31.0.101.4502").
    gpu: ?[]const u8 = null,
    gpu_vendor: ?[]const u8 = null,
    gpu_driver: ?[]const u8 = null,
    /// Values the app set while it ran (`Context`): the agent build, whether
    /// this launch followed an update.
    context: []const Context.Entry = &.{},
    /// The log-tail file written beside the report, or why there is none.
    log: ?Dump = null,
};

/// What a report is about (T4104). Written as the report's `kind=` line,
/// which the upload reads to tag the event `report_kind`, so a collector
/// keeps hangs apart from crashes.
pub const Kind = enum {
    crash,
    hang,
    /// Report a Problem (T4113): the user asked to send one. Nothing
    /// crashed, so there is no exception and no dump - only the note, the
    /// context lines and the log tail - and the upload sends it as an event
    /// rather than a minidump.
    feedback,

    /// The kind a report's `kind=` value names. Anything else (an older
    /// report with no such line, a garbled value) is a crash, which is what
    /// every report was before hangs had one.
    pub fn parse(value: ?[]const u8) Kind {
        const v = value orelse return .crash;
        return std.meta.stringToEnum(Kind, std.mem.trim(u8, v, " \t\r")) orelse .crash;
    }
};

/// Facts only the running app learns, set as it learns them and read by the
/// crash filter. Fixed slots and fixed buffers, so the crash path reads them
/// without allocating or locking.
///
/// A set racing a crash can at worst garble one value: the length is written
/// after the bytes, and a reader that sees a new length over old bytes prints
/// a diagnostic that is wrong, never one that reads out of bounds.
pub const Context = struct {
    pub const Key = enum {
        /// The bundled `ghoztty-agent` build stamp.
        agent,
        /// The version this launch was updated FROM, or `no`.
        just_updated,
    };

    pub const value_max = 64;
    const key_count = @typeInfo(Key).@"enum".fields.len;

    bufs: [key_count][value_max]u8 = undefined,
    lens: [key_count]std.atomic.Value(usize) = [_]std.atomic.Value(usize){.init(0)} ** key_count,

    pub const Entry = struct { key: []const u8, value: []const u8 };

    /// Store `value` for `key`, capped at `value_max` bytes, with control
    /// bytes turned into spaces so a value cannot add a line to the report.
    pub fn set(self: *Context, key: Key, value: []const u8) void {
        const i = @intFromEnum(key);
        const n = @min(value.len, value_max);
        // Shrink first, so a concurrent reader never sees the new length
        // over bytes that are not written yet.
        self.lens[i].store(0, .release);
        for (value[0..n], 0..) |c, j| self.bufs[i][j] = if (c < 0x20 or c == 0x7F) ' ' else c;
        self.lens[i].store(n, .release);
    }

    /// The entries that have been set, in `Key` order, written into `out`.
    pub fn entries(self: *const Context, out: *[key_count]Entry) []const Entry {
        var n: usize = 0;
        inline for (@typeInfo(Key).@"enum".fields) |f| {
            const len = self.lens[f.value].load(.acquire);
            if (len > 0) {
                out[n] = .{ .key = f.name, .value = self.bufs[f.value][0..len] };
                n += 1;
            }
        }
        return out[0..n];
    }

    pub const max_entries = key_count;
};

/// How many bytes of the app's log the crash filter copies beside the
/// report, and how many of the exit ledger.
pub const log_tail_bytes: usize = 256 * 1024;
pub const ledger_tail_bytes: usize = 16 * 1024;

/// Where a tail read starting mid-file should begin: just past the first
/// newline, so the copy opens on a whole line. A tail that read the whole
/// file (`truncated` false) starts at 0; a tail with no newline at all is
/// kept whole rather than dropped.
pub fn tailStart(bytes: []const u8, truncated: bool) usize {
    if (!truncated) return 0;
    const nl = std.mem.indexOfScalar(u8, bytes, '\n') orelse return 0;
    return nl + 1;
}

/// The header line that opens each section of the log-tail file, so a reader
/// (and `upload.zig`) can tell the app log from the exit ledger.
pub fn tailHeader(buf: []u8, name: []const u8, shown: usize, truncated: bool) []const u8 {
    return std.fmt.bufPrint(buf, "== {s} ({s}{d} bytes) ==\r\n", .{
        name, if (truncated) "last " else "", shown,
    }) catch buf[0..0];
}

pub const Access = struct {
    op: Op,
    target: usize,

    pub const Op = enum { read, write, execute, unknown };

    /// The first two `ExceptionInformation` slots of an access violation:
    /// 0 = read, 1 = write, 8 = DEP execute, then the inaccessible address.
    pub fn fromInformation(kind: usize, target: usize) Access {
        return .{
            .op = switch (kind) {
                0 => .read,
                1 => .write,
                8 => .execute,
                else => .unknown,
            },
            .target = target,
        };
    }
};

pub const Dump = union(enum) {
    /// The minidump's file name, beside the report.
    written: []const u8,
    /// Why no dump exists, as a short stable phrase.
    skipped: []const u8,
};

pub const code_access_violation: u32 = 0xC0000005;

/// The code a Zig panic is raised with on Windows (T2244), so a panic reaches
/// the same unhandled-exception filter - and the exit ledger - as a fault.
/// Bit 29 (the customer bit) is set, as Windows requires of an application's
/// own codes; the low three bytes spell `GZP`. A panic otherwise ends in
/// `ExitProcess(3)` in a shipping build and no filter ever runs.
pub const code_panic: u32 = 0xE0475A50;

/// `ExceptionInformation` slots of a `code_panic` exception.
pub const panic_param_msg_ptr = 0;
pub const panic_param_msg_len = 1;
/// The address the panic was raised from (Zig's `first_trace_addr`, else the
/// handler's return address), which the report names instead of the
/// RaiseException frame inside kernelbase.dll.
pub const panic_param_address = 2;
pub const panic_param_count = 3;

/// Longest panic message the report carries.
pub const message_max = 512;

/// The longest Report a Problem note a report keeps (T4113). The dialog's
/// field is one line; this bounds a pasted essay so the context lines after
/// it still fit the report buffer.
pub const note_max = 1024;

/// The address a report (and the exit ledger) names for an exception: the
/// panic site for a `code_panic`, which `RaiseException` would otherwise
/// misreport as a frame in kernelbase.dll, else the exception's own address.
/// One function so the two filters cannot disagree about where it died.
pub fn crashAddress(code: u32, params: []const usize, exception_address: usize) usize {
    if (code == code_panic and params.len >= panic_param_count) {
        const at = params[panic_param_address];
        if (at != 0) return at;
    }
    return exception_address;
}

/// A name for the exception codes a terminal is plausibly going to die of.
/// Unknown codes get no name; the hex code is always printed regardless.
pub fn codeName(code: u32) ?[]const u8 {
    return switch (code) {
        0xC0000005 => "access violation",
        0xC00000FD => "stack overflow",
        0x80000003 => "breakpoint",
        0xC000001D => "illegal instruction",
        0xC0000094 => "integer divide by zero",
        0xC0000409 => "stack buffer overrun",
        0xC0000374 => "heap corruption",
        0xC0000096 => "privileged instruction",
        0x80000002 => "datatype misalignment",
        0xE06D7363 => "C++ exception",
        code_panic => "Ghoztty panic",
        else => null,
    };
}

/// The stem both files share, `20261024T234512Z-1234`: sortable, unique per
/// process, and free of the characters a Windows file name cannot hold.
pub fn baseName(
    buf: []u8,
    year: u16,
    month: u16,
    day: u16,
    hour: u16,
    minute: u16,
    second: u16,
    pid: u32,
) []const u8 {
    return std.fmt.bufPrint(
        buf,
        "{d:0>4}{d:0>2}{d:0>2}T{d:0>2}{d:0>2}{d:0>2}Z-{d}",
        .{ year, month, day, hour, minute, second, pid },
    ) catch buf[0..0];
}

/// The report body. One `key=value` per line under a title, so a person can
/// read it and a script can grep it. Returns an empty slice only if `buf` is
/// too small for even the fixed fields.
pub fn format(buf: []u8, f: Fields) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    write(&w, f) catch {};
    return w.buffered();
}

fn write(w: *std.Io.Writer, f: Fields) std.Io.Writer.Error!void {
    try w.writeAll(switch (f.kind) {
        .crash => "Ghoztty crash report\r\n",
        .hang => "Ghoztty hang report\r\n",
        .feedback => "Ghoztty problem report\r\n",
    });
    try w.print("kind={s}\r\n", .{@tagName(f.kind)});
    try w.print("build={s}\r\nmode={s}\r\ntime={s}\r\n", .{ f.build, f.mode, f.time });
    try w.print("pid={d}\r\nthread={d}\r\n", .{ f.pid, f.thread });
    if (f.thread_kind) |k| try w.print("thread_kind={s}\r\n", .{k});
    if (f.kind == .hang) {
        // No exception, so no code, address or module: the dump's stack of
        // `thread` is the whole answer to "where was it stuck".
        if (f.hung_ms) |v| try w.print("hung_s={d}.{d:0>3}\r\n", .{ v / 1000, v % 1000 });
        return writeShared(w, f);
    }
    if (f.kind == .feedback) {
        // No exception either: what the user said is the whole subject.
        if (f.note) |n| {
            const shown = n[0..@min(n.len, note_max)];
            if (std.mem.trim(u8, shown, " \t\r\n").len > 0) try writeLine(w, "note", shown);
        }
        return writeShared(w, f);
    }
    try w.print("code=0x{X:0>8}", .{f.code});
    if (codeName(f.code)) |name| try w.print(" ({s})", .{name});
    try w.writeAll("\r\n");
    if (f.message) |m| {
        try w.writeAll("message=");
        const shown = m[0..@min(m.len, message_max)];
        for (shown) |c| try w.writeByte(if (c < 0x20 or c == 0x7F) ' ' else c);
        if (m.len > shown.len) try w.writeAll("...");
        try w.writeAll("\r\n");
    }
    try w.print("address=0x{X}\r\n", .{f.address});
    if (f.module) |m| {
        try w.print("module={s}+0x{X}\r\n", .{ m, f.address -% f.module_base });
    } else {
        try w.writeAll("module=unknown\r\n");
    }
    if (f.access) |a| try w.print("access={s} 0x{X}\r\n", .{ @tagName(a.op), a.target });
    return writeShared(w, f);
}

/// The lines every report kind ends with: the dump, the log tail and the
/// context.
fn writeShared(w: *std.Io.Writer, f: Fields) std.Io.Writer.Error!void {
    switch (f.dump) {
        .written => |name| try w.print("dump={s}\r\n", .{name}),
        .skipped => |why| try w.print("dump=none ({s})\r\n", .{why}),
    }
    if (f.log) |l| switch (l) {
        .written => |name| try w.print("log={s}\r\n", .{name}),
        .skipped => |why| try w.print("log=none ({s})\r\n", .{why}),
    };
    if (f.commit) |v| try w.print("commit={s}\r\n", .{v});
    if (f.channel) |v| try w.print("channel={s}\r\n", .{v});
    if (f.os_build) |v| try w.print("os_build={s}\r\n", .{v});
    if (f.uptime_ms) |v| try w.print("uptime_s={d}.{d:0>3}\r\n", .{ v / 1000, v % 1000 });
    if (f.monitors) |v| try w.print("monitors={d}\r\n", .{v});
    if (f.dpi) |v| try w.print("dpi={d}\r\n", .{v});
    if (f.gpu) |v| try writeLine(w, "gpu", v);
    if (f.gpu_vendor) |v| try writeLine(w, "gpu_vendor", v);
    if (f.gpu_driver) |v| try writeLine(w, "gpu_driver", v);
    for (f.context) |e| try writeLine(w, e.key, e.value);
}

/// `key=value` with the value forced onto one line: a driver string or an
/// app-set value cannot add a line of its own.
fn writeLine(w: *std.Io.Writer, key: []const u8, value: []const u8) std.Io.Writer.Error!void {
    try w.print("{s}=", .{key});
    for (value) |c| try w.writeByte(if (c < 0x20 or c == 0x7F) ' ' else c);
    try w.writeAll("\r\n");
}

test "baseName is sortable and pid-qualified" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings(
        "20260905T010203Z-4242",
        baseName(&buf, 2026, 9, 5, 1, 2, 3, 4242),
    );
}

test "baseName on a buffer too small is empty, not a crash" {
    var buf: [4]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), baseName(&buf, 2026, 9, 5, 1, 2, 3, 4242).len);
}

test "format names the code, the address, the module offset and the dump" {
    var buf: [1024]u8 = undefined;
    const text = format(&buf, .{
        .build = "1.37.2",
        .mode = "ReleaseFast",
        .time = "2026-10-24T23:45:12.123Z",
        .pid = 1234,
        .thread = 5678,
        .code = code_access_violation,
        .address = 0x7FF612341234,
        .module = "C:\\Ghoztty\\ghoztty.exe",
        .module_base = 0x7FF612340000,
        .access = Access.fromInformation(1, 0),
        .dump = .{ .written = "20261024T234512Z-1234.dmp" },
    });
    try std.testing.expectEqualStrings(
        "Ghoztty crash report\r\n" ++
            "kind=crash\r\n" ++
            "build=1.37.2\r\nmode=ReleaseFast\r\ntime=2026-10-24T23:45:12.123Z\r\n" ++
            "pid=1234\r\nthread=5678\r\n" ++
            "code=0xC0000005 (access violation)\r\n" ++
            "address=0x7FF612341234\r\n" ++
            "module=C:\\Ghoztty\\ghoztty.exe+0x1234\r\n" ++
            "access=write 0x0\r\n" ++
            "dump=20261024T234512Z-1234.dmp\r\n",
        text,
    );
}

test "format with an unknown code, no module and a skipped dump" {
    var buf: [1024]u8 = undefined;
    const text = format(&buf, .{
        .build = "1.37.2",
        .mode = "Debug",
        .time = "t",
        .pid = 1,
        .thread = 2,
        .code = 0xE0001234,
        .address = 0x10,
        .dump = .{ .skipped = "loader lock held" },
    });
    try std.testing.expect(std.mem.indexOf(u8, text, "code=0xE0001234\r\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "module=unknown\r\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "access=") == null);
    try std.testing.expect(std.mem.endsWith(u8, text, "dump=none (loader lock held)\r\n"));
}

test "format into a short buffer truncates rather than failing" {
    var buf: [24]u8 = undefined;
    const text = format(&buf, .{
        .build = "b",
        .mode = "m",
        .time = "t",
        .pid = 1,
        .thread = 2,
        .code = 0,
        .address = 0,
        .dump = .{ .skipped = "x" },
    });
    try std.testing.expect(text.len <= buf.len);
    try std.testing.expect(std.mem.startsWith(u8, text, "Ghoztty crash report"));
}

test "a panic report names the thread kind and carries the message on one line" {
    var buf: [1024]u8 = undefined;
    const text = format(&buf, .{
        .build = "1.37.2",
        .mode = "ReleaseFast",
        .time = "t",
        .pid = 7,
        .thread = 9,
        .thread_kind = "renderer",
        .code = code_panic,
        .message = "index out of bounds\r\nsecond line",
        .address = 0x1000,
        .dump = .{ .written = "x.dmp" },
    });
    try std.testing.expect(std.mem.indexOf(u8, text, "thread=9\r\nthread_kind=renderer\r\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "code=0xE0475A50 (Ghoztty panic)\r\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "message=index out of bounds  second line\r\naddress=") != null);
}

test "crashAddress names the panic site for a panic and the fault address otherwise" {
    const params = [_]usize{ 0x10, 4, 0x7FF600001234 };
    try std.testing.expectEqual(@as(usize, 0x7FF600001234), crashAddress(code_panic, &params, 0x7FFB0000AAAA));
    // A panic record missing its parameters falls back rather than reading past them.
    try std.testing.expectEqual(@as(usize, 0x7FFB0000AAAA), crashAddress(code_panic, params[0..2], 0x7FFB0000AAAA));
    // A zero panic site falls back too.
    const zero = [_]usize{ 0x10, 4, 0 };
    try std.testing.expectEqual(@as(usize, 0x7FFB0000AAAA), crashAddress(code_panic, &zero, 0x7FFB0000AAAA));
    // Any other code is its own address, whatever its parameters say.
    try std.testing.expectEqual(@as(usize, 0x500), crashAddress(code_access_violation, &params, 0x500));
}

test "T4104 a hang report says kind=hang, for how long, and has no exception lines" {
    var buf: [1024]u8 = undefined;
    const text = format(&buf, .{
        .kind = .hang,
        .hung_ms = 12_345,
        .build = "1.58.0",
        .mode = "ReleaseFast",
        .time = "t",
        .pid = 7,
        .thread = 9,
        .thread_kind = "main",
        .code = 0,
        .address = 0,
        .dump = .{ .written = "x.dmp" },
        .uptime_ms = 2000,
    });
    try std.testing.expect(std.mem.startsWith(u8, text, "Ghoztty hang report\r\nkind=hang\r\nbuild=1.58.0\r\n"));
    try std.testing.expect(std.mem.indexOf(u8, text, "thread=9\r\nthread_kind=main\r\nhung_s=12.345\r\ndump=x.dmp\r\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "code=") == null);
    try std.testing.expect(std.mem.indexOf(u8, text, "module=") == null);
    try std.testing.expect(std.mem.indexOf(u8, text, "uptime_s=2.000\r\n") != null);
}

test "T4104 a crash report says kind=crash" {
    var buf: [1024]u8 = undefined;
    const text = format(&buf, .{ .build = "b", .mode = "m", .time = "t", .pid = 1, .thread = 2, .code = 0, .address = 0, .dump = .{ .skipped = "x" } });
    try std.testing.expect(std.mem.startsWith(u8, text, "Ghoztty crash report\r\nkind=crash\r\nbuild=b\r\n"));
}

test "T4104 Kind.parse: hang is a hang, anything else is a crash" {
    try std.testing.expectEqual(Kind.hang, Kind.parse("hang"));
    try std.testing.expectEqual(Kind.hang, Kind.parse("hang\r"));
    try std.testing.expectEqual(Kind.crash, Kind.parse("crash"));
    try std.testing.expectEqual(Kind.crash, Kind.parse(null));
    try std.testing.expectEqual(Kind.crash, Kind.parse("hang\r\nX-Injected: 1"));
    try std.testing.expectEqual(Kind.crash, Kind.parse(""));
}

test "a fault report has no thread_kind or message lines" {
    var buf: [1024]u8 = undefined;
    const text = format(&buf, .{
        .build = "b",
        .mode = "m",
        .time = "t",
        .pid = 1,
        .thread = 2,
        .code = code_access_violation,
        .address = 0,
        .dump = .{ .skipped = "x" },
    });
    try std.testing.expect(std.mem.indexOf(u8, text, "thread_kind=") == null);
    try std.testing.expect(std.mem.indexOf(u8, text, "message=") == null);
}

test "a long panic message is capped and marked" {
    var buf: [2048]u8 = undefined;
    const long = "x" ** (message_max + 100);
    const text = format(&buf, .{
        .build = "b",
        .mode = "m",
        .time = "t",
        .pid = 1,
        .thread = 2,
        .code = code_panic,
        .message = long,
        .address = 0,
        .dump = .{ .skipped = "x" },
    });
    try std.testing.expect(std.mem.indexOf(u8, text, "message=" ++ ("x" ** message_max) ++ "...\r\n") != null);
}

test "T4102 the report carries the context lines, one line each, after the dump" {
    var buf: [2048]u8 = undefined;
    var ctx: Context = .{};
    ctx.set(.agent, "20261205-abc1234");
    ctx.set(.just_updated, "1.57.16\r\ninjected=1");
    var entries: [Context.max_entries]Context.Entry = undefined;
    const text = format(&buf, .{
        .build = "1.57.17",
        .mode = "ReleaseFast",
        .time = "t",
        .pid = 1,
        .thread = 2,
        .code = code_access_violation,
        .address = 0x10,
        .dump = .{ .written = "x.dmp" },
        .log = .{ .written = "x.log" },
        .commit = "fb115f0c38",
        .channel = "stable",
        .os_build = "10.0.26100",
        .uptime_ms = 3_600_042,
        .monitors = 2,
        .dpi = 144,
        .gpu = "NVIDIA GeForce RTX 4080\nx",
        .gpu_vendor = "NVIDIA Corporation",
        .gpu_driver = "4.6.0 NVIDIA 566.36",
        .context = ctx.entries(&entries),
    });
    try std.testing.expect(std.mem.indexOf(u8, text, "dump=x.dmp\r\nlog=x.log\r\ncommit=fb115f0c38\r\nchannel=stable\r\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "os_build=10.0.26100\r\nuptime_s=3600.042\r\nmonitors=2\r\ndpi=144\r\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "gpu=NVIDIA GeForce RTX 4080 x\r\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "gpu_driver=4.6.0 NVIDIA 566.36\r\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "agent=20261205-abc1234\r\n") != null);
    // A value with a newline cannot start a line of its own.
    try std.testing.expect(std.mem.indexOf(u8, text, "just_updated=1.57.16  injected=1\r\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "\r\ninjected=") == null);
}

test "T4102 Context keeps only what was set, capped, and a re-set replaces" {
    var ctx: Context = .{};
    var entries: [Context.max_entries]Context.Entry = undefined;
    try std.testing.expectEqual(@as(usize, 0), ctx.entries(&entries).len);
    ctx.set(.just_updated, "no");
    ctx.set(.just_updated, "1.57.1");
    ctx.set(.agent, "a" ** (Context.value_max + 10));
    const e = ctx.entries(&entries);
    try std.testing.expectEqual(@as(usize, 2), e.len);
    try std.testing.expectEqualStrings("agent", e[0].key);
    try std.testing.expectEqual(Context.value_max, e[0].value.len);
    try std.testing.expectEqualStrings("just_updated", e[1].key);
    try std.testing.expectEqualStrings("1.57.1", e[1].value);
}

test "T4102 a report with no context says nothing it does not know" {
    var buf: [1024]u8 = undefined;
    const text = format(&buf, .{
        .build = "b",
        .mode = "m",
        .time = "t",
        .pid = 1,
        .thread = 2,
        .code = 0,
        .address = 0,
        .dump = .{ .skipped = "x" },
    });
    inline for (.{ "log=", "commit=", "os_build=", "uptime_s=", "monitors=", "gpu=", "agent=" }) |k|
        try std.testing.expect(std.mem.indexOf(u8, text, k) == null);
}

test "T4102 tailStart opens a mid-file tail on a whole line" {
    try std.testing.expectEqual(@as(usize, 0), tailStart("partial\nwhole\n", false));
    try std.testing.expectEqual(@as(usize, 8), tailStart("partial\nwhole\n", true));
    // No newline at all: keep it rather than drop everything.
    try std.testing.expectEqual(@as(usize, 0), tailStart("no newline", true));
    var hb: [96]u8 = undefined;
    try std.testing.expectEqualStrings("== ghoztty.log (last 10 bytes) ==\r\n", tailHeader(&hb, "ghoztty.log", 10, true));
    try std.testing.expectEqualStrings("== exit-log.txt (7 bytes) ==\r\n", tailHeader(&hb, "exit-log.txt", 7, false));
}

test "access violation kinds" {
    try std.testing.expectEqual(Access.Op.read, Access.fromInformation(0, 0).op);
    try std.testing.expectEqual(Access.Op.write, Access.fromInformation(1, 0).op);
    try std.testing.expectEqual(Access.Op.execute, Access.fromInformation(8, 0).op);
    try std.testing.expectEqual(Access.Op.unknown, Access.fromInformation(3, 0).op);
}

test "T4113 a problem report says kind=feedback, carries the note on one line, and has no exception lines" {
    var buf: [2048]u8 = undefined;
    const text = format(&buf, .{
        .kind = .feedback,
        .note = "tabs vanish\r\nafter resume",
        .build = "1.58.0",
        .mode = "ReleaseFast",
        .time = "t",
        .pid = 7,
        .thread = 8,
        .code = 0,
        .address = 0,
        .dump = .{ .skipped = "a problem report has no dump" },
        .log = .{ .written = "x.log" },
    });
    try std.testing.expect(std.mem.startsWith(u8, text, "Ghoztty problem report\r\nkind=feedback\r\nbuild=1.58.0\r\n"));
    try std.testing.expect(std.mem.indexOf(u8, text, "note=tabs vanish  after resume\r\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "code=") == null);
    try std.testing.expect(std.mem.indexOf(u8, text, "address=") == null);
    try std.testing.expect(std.mem.indexOf(u8, text, "log=x.log\r\n") != null);
    try std.testing.expectEqual(Kind.feedback, Kind.parse("feedback"));
}

test "T4113 a blank note is left out and a long one is capped" {
    var buf: [4096]u8 = undefined;
    const base: Fields = .{ .kind = .feedback, .build = "b", .mode = "m", .time = "t", .pid = 1, .thread = 2, .code = 0, .address = 0, .dump = .{ .skipped = "x" } };
    var f = base;
    f.note = "   ";
    try std.testing.expect(std.mem.indexOf(u8, format(&buf, f), "note=") == null);
    f.note = "y" ** (note_max + 50);
    const text = format(&buf, f);
    try std.testing.expect(std.mem.indexOf(u8, text, "note=" ++ ("y" ** note_max) ++ "\r\n") != null);
}
