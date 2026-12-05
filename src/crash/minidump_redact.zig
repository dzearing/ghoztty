//! Take terminal text out of a minidump before it can leave the machine
//! (T4102).
//!
//! A minidump always carries every thread's stack, and a stack is where text
//! sits in transit: the PTY reader's read buffer is a stack array, so the last
//! screenful the shell printed is in the dump of any Ghoztty crash, whichever
//! thread died. dbghelp's own `MiniDumpFilterMemory` was measured leaving that
//! buffer intact (`test\win32\crash-report.ps1` section J), so the dump is
//! redacted here instead, by rule rather than by hoping:
//!
//!  - Every 8-byte word of captured memory outside a module image is kept
//!    only if it is a plausible POINTER - into a loaded module (a return
//!    address) or into a captured stack (a saved frame pointer) - or a small
//!    integer (< 0x10000). Everything else is zeroed. That is exactly what a
//!    stack walk needs, and text is never a pointer.
//!  - Memory inside a module image (the code bytes around the faulting
//!    instruction) is the module's own and is kept.
//!  - Each thread context keeps RIP and the general-purpose registers that
//!    pass the same pointer rule; the FPU/SSE save area, the vector
//!    registers and the AVX state are zeroed, since a memcpy in flight holds
//!    text in exactly those.
//!
//! The same function runs at crash time on the freshly written file (mapped,
//! so the crash path allocates nothing) and again at send time, which also
//! covers a pending dump written by an older build. Running it twice is a
//! no-op the second time.
//!
//! Pure: it takes the file's bytes, edits them in place, never moves or
//! resizes anything, and checks every offset against the slice, so a
//! truncated or hostile file is an error, not a crash.

const std = @import("std");

pub const Error = error{ NotAMinidump, Malformed };

pub const Stats = struct {
    /// Memory words zeroed.
    words: usize = 0,
    /// Thread contexts whose registers were scrubbed.
    contexts: usize = 0,
};

const stream_thread_list = 3;
const stream_module_list = 4;
const stream_memory_list = 5;
const stream_exception = 6;
const stream_memory64_list = 9;

/// x64 CONTEXT: size and the offsets this touches.
const context_size = 0x4D0;
const ctx_gpr_start = 0x78; // Rax
const ctx_rip = 0xF8;
const ctx_flt_start = 0x100; // FltSave (XMM_SAVE_AREA32), then VectorRegister[26]
const ctx_vector_end = 0x4A0;
/// CONTEXT_EX follows an extended (XSTATE) context: three {i32 offset, u32
/// length} pairs - All, Legacy, XState - offsets relative to CONTEXT_EX.
const context_ex_size = 24;
const xsave_header_size = 64;

const Range = struct { start: u64, end: u64 };

/// The most modules / threads whose address ranges are remembered. A real
/// Ghoztty process has ~90 modules and ~100 threads; past these caps the
/// remaining ranges are simply not counted as pointer targets, which zeroes
/// MORE, never less.
const max_ranges = 1024;

pub fn redact(bytes: []u8) Error!Stats {
    if (bytes.len < 32 or !std.mem.eql(u8, bytes[0..4], "MDMP")) return error.NotAMinidump;
    const n_streams = try rd(u32, bytes, 8);
    const dir_rva = try rd(u32, bytes, 12);

    var modules: [max_ranges]Range = undefined;
    var n_modules: usize = 0;
    var stacks: [max_ranges]Range = undefined;
    var n_stacks: usize = 0;

    // Pass 1: the address ranges a kept pointer may point into.
    for (0..n_streams) |s| {
        const e = dir_rva + 12 * s;
        const kind = try rd(u32, bytes, e);
        const rva = try rd(u32, bytes, e + 8);
        switch (kind) {
            stream_module_list => {
                const n = try rd(u32, bytes, rva);
                for (0..n) |i| {
                    const m = rva + 4 + 108 * i;
                    const base = try rd(u64, bytes, m);
                    const size = try rd(u32, bytes, m + 8);
                    if (n_modules < max_ranges) {
                        modules[n_modules] = .{ .start = base, .end = base +| size };
                        n_modules += 1;
                    }
                }
            },
            stream_thread_list => {
                const n = try rd(u32, bytes, rva);
                for (0..n) |i| {
                    const t = rva + 4 + 48 * i;
                    const start = try rd(u64, bytes, t + 24);
                    const size = try rd(u32, bytes, t + 32);
                    if (n_stacks < max_ranges) {
                        stacks[n_stacks] = .{ .start = start, .end = start +| size };
                        n_stacks += 1;
                    }
                }
            },
            else => {},
        }
    }
    const rules: Rules = .{ .modules = modules[0..n_modules], .stacks = stacks[0..n_stacks] };

    // Pass 2: redact.
    var stats: Stats = .{};
    for (0..n_streams) |s| {
        const e = dir_rva + 12 * s;
        const kind = try rd(u32, bytes, e);
        const rva = try rd(u32, bytes, e + 8);
        switch (kind) {
            stream_thread_list => {
                const n = try rd(u32, bytes, rva);
                for (0..n) |i| {
                    const t = rva + 4 + 48 * i;
                    const start = try rd(u64, bytes, t + 24);
                    const size = try rd(u32, bytes, t + 32);
                    const mem = try rd(u32, bytes, t + 36);
                    stats.words += try filterMemory(bytes, rules, start, mem, size);
                    const ctx_size = try rd(u32, bytes, t + 40);
                    const ctx = try rd(u32, bytes, t + 44);
                    if (try scrubContext(bytes, rules, ctx, ctx_size)) stats.contexts += 1;
                }
            },
            stream_memory_list => {
                const n = try rd(u32, bytes, rva);
                for (0..n) |i| {
                    const d = rva + 4 + 16 * i;
                    const start = try rd(u64, bytes, d);
                    const size = try rd(u32, bytes, d + 8);
                    const mem = try rd(u32, bytes, d + 12);
                    stats.words += try filterMemory(bytes, rules, start, mem, size);
                }
            },
            stream_memory64_list => {
                const n = try rd(u64, bytes, rva);
                var data = try rd(u64, bytes, rva + 8);
                var i: u64 = 0;
                while (i < n) : (i += 1) {
                    const d = try idx(rva + 16 + 16 * i);
                    const start = try rd(u64, bytes, d);
                    const size = try rd(u64, bytes, d + 8);
                    stats.words += try filterMemory(bytes, rules, start, try idx(data), try idx(size));
                    data +|= size;
                }
            },
            stream_exception => {
                // MINIDUMP_EXCEPTION_STREAM: the faulting thread's context
                // is a separate copy at offset 160.
                const ctx_size = try rd(u32, bytes, rva + 160);
                const ctx = try rd(u32, bytes, rva + 164);
                if (try scrubContext(bytes, rules, ctx, ctx_size)) stats.contexts += 1;
            },
            else => {},
        }
    }
    return stats;
}

const Rules = struct {
    modules: []const Range,
    stacks: []const Range,

    fn inAny(ranges: []const Range, v: u64) bool {
        for (ranges) |r| if (v >= r.start and v < r.end) return true;
        return false;
    }

    /// A value worth keeping: a small integer, or a pointer into a module or
    /// a captured stack.
    fn keep(self: Rules, v: u64) bool {
        return v < 0x10000 or inAny(self.modules, v) or inAny(self.stacks, v);
    }

    fn inModule(self: Rules, start: u64, size: u64) bool {
        for (self.modules) |r| if (start >= r.start and start +| size <= r.end) return true;
        return false;
    }
};

/// Zero every word of the memory at `[rva, rva+size)` (captured from virtual
/// address `start`) that `Rules.keep` rejects. Memory inside a module image
/// is left alone. Words are taken at 8-byte-aligned VIRTUAL addresses, and a
/// partial word at either end is zeroed outright.
fn filterMemory(bytes: []u8, rules: Rules, start: u64, rva: usize, size: usize) Error!usize {
    if (size == 0) return 0;
    if (rva > bytes.len or size > bytes.len - rva) return error.Malformed;
    if (rules.inModule(start, size)) return 0;
    const mem = bytes[rva..][0..size];
    var zeroed: usize = 0;
    // Bytes before the first aligned word.
    const lead: usize = @intCast((8 - (start % 8)) % 8);
    const head = @min(lead, mem.len);
    if (head > 0 and !allZero(mem[0..head])) {
        @memset(mem[0..head], 0);
        zeroed += 1;
    }
    var off = head;
    while (off + 8 <= mem.len) : (off += 8) {
        const w = std.mem.readInt(u64, mem[off..][0..8], .little);
        if (!rules.keep(w)) {
            @memset(mem[off..][0..8], 0);
            zeroed += 1;
        }
    }
    if (off < mem.len and !allZero(mem[off..])) {
        @memset(mem[off..], 0);
        zeroed += 1;
    }
    return zeroed;
}

fn allZero(b: []const u8) bool {
    for (b) |c| if (c != 0) return false;
    return true;
}

/// Scrub one x64 CONTEXT at `[rva, rva+size)`. Returns false for a context
/// too small to be one (left as it is: it is not ours to guess at).
fn scrubContext(bytes: []u8, rules: Rules, rva: usize, size: usize) Error!bool {
    if (size < context_size) return false;
    if (rva > bytes.len or size > bytes.len - rva) return error.Malformed;
    const ctx = bytes[rva..][0..size];
    var off: usize = ctx_gpr_start;
    while (off < ctx_rip) : (off += 8) {
        const v = std.mem.readInt(u64, ctx[off..][0..8], .little);
        if (!rules.keep(v)) @memset(ctx[off..][0..8], 0);
    }
    @memset(ctx[ctx_flt_start..ctx_vector_end], 0);
    // An extended context: zero the XSAVE data past its header (the AVX
    // upper halves), keeping CONTEXT_EX and the header so it still parses.
    if (size >= context_size + context_ex_size) {
        const ex = context_size;
        const xs_off = std.mem.readInt(i32, ctx[ex + 16 ..][0..4], .little);
        const xs_len = std.mem.readInt(u32, ctx[ex + 20 ..][0..4], .little);
        if (xs_off > 0 and xs_len > xsave_header_size) {
            const from = ex + @as(usize, @intCast(xs_off)) + xsave_header_size;
            const to = ex + @as(usize, @intCast(xs_off)) + xs_len;
            if (to <= ctx.len) @memset(ctx[from..to], 0);
        }
    }
    return true;
}

fn rd(comptime T: type, bytes: []const u8, off: usize) Error!T {
    if (off > bytes.len or bytes.len - off < @sizeOf(T)) return error.Malformed;
    return std.mem.readInt(T, bytes[off..][0..@sizeOf(T)], .little);
}

fn idx(v: u64) Error!usize {
    return std.math.cast(usize, v) orelse error.Malformed;
}

// --- Tests -------------------------------------------------------------------

const testing = std.testing;

/// A minimal dump: one module, one thread with a stack and an extended
/// context, a memory list naming the stack again plus a heap range and a
/// range inside the module, and an exception stream with its own context.
const Fixture = struct {
    buf: [8192]u8 = [_]u8{0} ** 8192,
    const module_base: u64 = 0x7FF600000000;
    const stack_va: u64 = 0x2E0BEF528;
    const heap_va: u64 = 0x1F000000000;
    const code_va: u64 = module_base + 0x1000;
    const stack_rva = 2048;
    const stack_len = 64;
    const heap_rva = 2200;
    const code_rva = 2300;
    const ctx_rva = 3000;
    const exc_ctx_rva = 5000;
    const ctx_len = 1663;

    fn wr(self: *Fixture, comptime T: type, off: usize, v: T) void {
        std.mem.writeInt(T, self.buf[off..][0..@sizeOf(T)], v, .little);
    }

    fn build(self: *Fixture) void {
        @memcpy(self.buf[0..4], "MDMP");
        self.wr(u32, 8, 4); // streams
        self.wr(u32, 12, 32); // directory
        const streams = [_][3]u32{
            .{ stream_thread_list, 52, 100 },
            .{ stream_module_list, 112, 200 },
            .{ stream_memory_list, 52, 400 },
            .{ stream_exception, 168, 500 },
        };
        for (streams, 0..) |st, i| {
            self.wr(u32, 32 + 12 * i, st[0]);
            self.wr(u32, 32 + 12 * i + 4, st[1]);
            self.wr(u32, 32 + 12 * i + 8, st[2]);
        }
        // Thread list.
        self.wr(u32, 100, 1);
        self.wr(u64, 104 + 24, stack_va);
        self.wr(u32, 104 + 32, stack_len);
        self.wr(u32, 104 + 36, stack_rva);
        self.wr(u32, 104 + 40, ctx_len);
        self.wr(u32, 104 + 44, ctx_rva);
        // Module list.
        self.wr(u32, 200, 1);
        self.wr(u64, 204, module_base);
        self.wr(u32, 212, 0x100000);
        // Memory list: the stack again, a heap range, a code range.
        self.wr(u32, 400, 3);
        self.wr(u64, 404, stack_va);
        self.wr(u32, 412, stack_len);
        self.wr(u32, 416, stack_rva);
        self.wr(u64, 420, heap_va);
        self.wr(u32, 428, 16);
        self.wr(u32, 432, heap_rva);
        self.wr(u64, 436, code_va);
        self.wr(u32, 444, 16);
        self.wr(u32, 448, code_rva);
        // Exception stream context.
        self.wr(u32, 500 + 160, ctx_len);
        self.wr(u32, 500 + 164, exc_ctx_rva);

        // Stack contents: text, a return address, a frame pointer, a small int.
        @memcpy(self.buf[stack_rva..][0..24], "...[HGZT4102MARKER C:\\Us");
        self.wr(u64, stack_rva + 24, module_base + 0x1234);
        self.wr(u64, stack_rva + 32, stack_va + 16);
        self.wr(u64, stack_rva + 40, 42);
        @memcpy(self.buf[stack_rva + 48 ..][0..16], "secret-screen-tx");
        @memcpy(self.buf[heap_rva..][0..16], "heap text here!!");
        @memcpy(self.buf[code_rva..][0..16], "\x48\x89\x5c\x24\x08CODEBYTES!!");
        for ([_]usize{ ctx_rva, exc_ctx_rva }) |c| {
            self.wr(u64, c + ctx_gpr_start, 0x4b52414d32303154); // "T102MARK" as a register
            self.wr(u64, c + 0x98, stack_va + 8); // Rsp
            self.wr(u64, c + ctx_rip, module_base + 0x2000);
            @memcpy(self.buf[c + ctx_flt_start + 0xA0 ..][0..16], "xmm-held-text!!!");
            // CONTEXT_EX: XState at +0x40 from CONTEXT_EX, 320 bytes.
            self.wr(i32, c + context_size + 16, 0x40);
            self.wr(u32, c + context_size + 20, 320);
            self.wr(u64, c + context_size + 0x40, 0x7); // XSAVE header mask: kept
            @memcpy(self.buf[c + context_size + 0x40 + 64 ..][0..16], "ymm-upper-text!!");
        }
    }
};

test "T4102 redact removes text from stacks, heap ranges and registers and keeps what a stack walk needs" {
    var f: Fixture = .{};
    f.build();
    const st = try redact(&f.buf);
    try testing.expect(st.words > 0);
    try testing.expectEqual(@as(usize, 2), st.contexts);
    const b = &f.buf;
    for ([_][]const u8{ "GZT4102", "MARKER", "secret-screen", "heap text", "xmm-held", "ymm-upper", "T102MARK" }) |needle|
        try testing.expect(std.mem.indexOf(u8, b, needle) == null);
    // Kept: the return address, the frame pointer, the small integer.
    try testing.expectEqual(Fixture.module_base + 0x1234, std.mem.readInt(u64, b[Fixture.stack_rva + 24 ..][0..8], .little));
    try testing.expectEqual(Fixture.stack_va + 16, std.mem.readInt(u64, b[Fixture.stack_rva + 32 ..][0..8], .little));
    try testing.expectEqual(@as(u64, 42), std.mem.readInt(u64, b[Fixture.stack_rva + 40 ..][0..8], .little));
    // Kept: code bytes inside the module image, RIP, RSP, the XSAVE header.
    try testing.expect(std.mem.indexOf(u8, b, "CODEBYTES!!") != null);
    for ([_]usize{ Fixture.ctx_rva, Fixture.exc_ctx_rva }) |c| {
        try testing.expectEqual(Fixture.module_base + 0x2000, std.mem.readInt(u64, b[c + ctx_rip ..][0..8], .little));
        try testing.expectEqual(Fixture.stack_va + 8, std.mem.readInt(u64, b[c + 0x98 ..][0..8], .little));
        try testing.expectEqual(@as(u64, 7), std.mem.readInt(u64, b[c + context_size + 0x40 ..][0..8], .little));
    }
    // The structure did not move: still a minidump with the same directory.
    try testing.expectEqualStrings("MDMP", b[0..4]);
    try testing.expectEqual(@as(u32, 4), std.mem.readInt(u32, b[8..12], .little));
}

test "T4102 redact is idempotent" {
    var f: Fixture = .{};
    f.build();
    _ = try redact(&f.buf);
    var copy = f.buf;
    const again = try redact(&copy);
    try testing.expectEqual(@as(usize, 0), again.words);
    try testing.expectEqualSlices(u8, &f.buf, &copy);
}

test "T4102 redact refuses what is not a minidump and a directory that points outside the file" {
    var junk = [_]u8{0} ** 64;
    try testing.expectError(error.NotAMinidump, redact(&junk));
    var f: Fixture = .{};
    f.build();
    // Point the memory list's heap range far past the end of the file.
    std.mem.writeInt(u32, f.buf[432..][0..4], 1 << 30, .little);
    try testing.expectError(error.Malformed, redact(&f.buf));
    // A truncated file.
    var g: Fixture = .{};
    g.build();
    try testing.expectError(error.Malformed, redact(g.buf[0..300]));
}
