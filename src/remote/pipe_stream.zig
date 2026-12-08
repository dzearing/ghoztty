//! A Windows-named-pipe-backed bidirectional byte stream (T89c) — the Windows
//! analogue of `socket_stream.zig`'s `SocketStream`: where that wraps a connected
//! socket fd so `read`→`recv` and `write`→`send`, this wraps a connected named
//! pipe HANDLE so `read`→overlapped `ReadFile` and `write`→overlapped `WriteFile`.
//! It is the transport under the agent's `--listen-pipe` mode (the secure local
//! session-persistence channel on Windows, standing in for the Mac's 0600
//! AF_UNIX socket) and the client side's `tcp_dial.dialPipe`.
//!
//! This module also owns the two endpoint helpers so ALL Windows named-pipe
//! transport logic lives in one place:
//!   - `PipeListener`: bind `\\.\pipe\<name>` with an owner-only DACL (the
//!     IpcServer SDDL pattern — the DACL stands in for the Mac's SO_PEERCRED
//!     same-uid gate) and accept connections, one fresh pipe instance each.
//!   - `dialHandle`: client connect with the PIPE_BUSY→WaitNamedPipe retry loop
//!     (the `os/ipc_client.zig` pattern) + FILE_FLAG_OVERLAPPED.
//!
//! ## Why overlapped I/O (and not plain blocking ReadFile)
//! The `Stream` contract requires `close` to be safe concurrently with a blocked
//! `read` on another thread AND to unblock it (the mux pump parks in `read`).
//! A synchronous `CloseHandle` with a blocking `ReadFile` in flight DEADLOCKS
//! until that I/O completes (the exact PtyChild teardown bug T89b fixed), so
//! every handle here is opened overlapped and `close` does `CancelIoEx` first:
//! the parked read completes with `OPERATION_ABORTED`, which maps to EOF.
//!
//! ## EOF / reset mapping (mirrors `SocketStream`)
//! A peer-closed or torn-down pipe is reported as EOF (`read` returns 0), never
//! an error: `BROKEN_PIPE` / `PIPE_NOT_CONNECTED` / `NO_DATA` / a cancelled or
//! already-closed handle all → 0. `write` to a dead peer → 0, which `writeAll`
//! turns into `error.WriteZero` (a dead lane), exactly like `SocketStream`.
//!
//! The close-vs-read handle race (a reader that passed the `closed` check and
//! issues `ReadFile` after `CloseHandle` recycled the handle value) is the same
//! accepted-and-documented class as `SocketStream`'s fd race: the atomic
//! `closed` flag narrows it and the daemon's one-reader/one-writer usage never
//! exercises it in practice.
//!
//! POSIX builds get compile-clean stubs (`error.PipeUnsupported` /
//! `unreachable`) so `tcp_dial.zig` can reference the types unconditionally;
//! the comptime OS gates in the callers keep them unreached.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

const server = @import("agent/server.zig");
const connection = @import("connection.zig");

pub const PipeStream = if (builtin.os.tag == .windows)
    win.Stream
else
    stub.Stream;

pub const PipeListener = if (builtin.os.tag == .windows)
    win.Listener
else
    stub.Listener;

/// Client connect: open `name` (a full `\\.\pipe\...` path) for duplex
/// overlapped I/O. `error.FileNotFound` means nothing is listening (a dead
/// pipe name simply stops existing on Windows — the liveness probe callers
/// rely on this). PIPE_BUSY (all instances momentarily taken) is retried via
/// `WaitNamedPipeW` with a bounded attempt count.
pub const dialHandle = if (builtin.os.tag == .windows)
    win.dialHandle
else
    stub.dialHandle;

/// `dialHandle` with the PIPE_BUSY wait bounded to `busy_budget_ms` instead of
/// the default ten seconds.
///
/// A dial that is a PROBE — "is anyone home, and is this pipe free?" — must not
/// spend the default budget: a busy pipe answers that question already (someone
/// is attached to it), and on a startup path the ten seconds are paid serially,
/// once per pipe, before the agent can serve anybody (T1593). Callers that are
/// genuinely trying to *reach* a peer keep `dialHandle`; callers deciding
/// whether a peer is reachable at all use this.
pub const dialHandleWithin = if (builtin.os.tag == .windows)
    win.dialHandleWithin
else
    stub.dialHandleWithin;

/// The PIPE_BUSY budget `dialHandle` spends: the listener replaces its instance
/// right after each accept, and a dial that lands in that gap must not fail.
pub const default_busy_budget_ms: u32 = 10_000;

// -----------------------------------------------------------------------------
// POSIX stubs — never executed; they exist so the types/fns resolve on all
// targets (callers are comptime-gated on .windows).
// -----------------------------------------------------------------------------

const stub = struct {
    const Stream = struct {
        _unused: u8 = 0,

        pub fn serverStream(self: *@This()) server.Stream {
            _ = self;
            unreachable; // POSIX: pipe transport is Windows-only
        }
        pub fn connectionStream(self: *@This()) connection.Stream {
            _ = self;
            unreachable; // POSIX: pipe transport is Windows-only
        }
    };

    const Listener = struct {
        _unused: u8 = 0,

        pub const BindError = error{ AlreadyListening, BindFailed, OutOfMemory };
        pub fn bind(alloc: Allocator, name: []const u8) BindError!@This() {
            _ = alloc;
            _ = name;
            return error.BindFailed;
        }
        pub fn accept(self: *@This()) !*anyopaque {
            _ = self;
            unreachable;
        }
        pub fn cancelAccept(self: *@This()) void {
            _ = self;
        }
        pub fn deinit(self: *@This()) void {
            _ = self;
        }
    };

    fn dialHandle(alloc: Allocator, name: []const u8) !*anyopaque {
        _ = alloc;
        _ = name;
        return error.PipeUnsupported;
    }

    fn dialHandleWithin(alloc: Allocator, name: []const u8, budget_ms: u32) !*anyopaque {
        _ = alloc;
        _ = name;
        _ = budget_ms;
        return error.PipeUnsupported;
    }
};

// -----------------------------------------------------------------------------
// Windows implementation
// -----------------------------------------------------------------------------

const win = struct {
    const W = std.os.windows;
    const k32 = W.kernel32;

    // --- Win32 declarations missing from std --------------------------------
    const FILE_FLAG_FIRST_PIPE_INSTANCE: W.DWORD = 0x00080000;
    const PIPE_REJECT_REMOTE_CLIENTS: W.DWORD = 0x00000008;
    const PIPE_UNLIMITED_INSTANCES: W.DWORD = 255;
    const CREATE_EVENT_MANUAL_RESET: W.DWORD = 0x00000001;
    const EVENT_ALL_ACCESS: W.DWORD = 0x001F0003;
    const TOKEN_QUERY: W.DWORD = 0x0008;
    const TokenUser: c_int = 1;
    const SDDL_REVISION_1: W.DWORD = 1;

    const SID_AND_ATTRIBUTES = extern struct {
        Sid: *anyopaque,
        Attributes: W.DWORD,
    };
    const TOKEN_USER = extern struct {
        User: SID_AND_ATTRIBUTES,
    };

    extern "kernel32" fn ConnectNamedPipe(
        hNamedPipe: W.HANDLE,
        lpOverlapped: ?*W.OVERLAPPED,
    ) callconv(.winapi) W.BOOL;
    extern "kernel32" fn DisconnectNamedPipe(
        hNamedPipe: W.HANDLE,
    ) callconv(.winapi) W.BOOL;
    extern "kernel32" fn WaitNamedPipeW(
        lpNamedPipeName: [*:0]const u16,
        nTimeOut: W.DWORD,
    ) callconv(.winapi) W.BOOL;
    extern "kernel32" fn GetCurrentProcess() callconv(.winapi) W.HANDLE;
    extern "kernel32" fn LocalFree(hMem: ?*anyopaque) callconv(.winapi) ?*anyopaque;
    extern "advapi32" fn OpenProcessToken(
        ProcessHandle: W.HANDLE,
        DesiredAccess: W.DWORD,
        TokenHandle: *W.HANDLE,
    ) callconv(.winapi) W.BOOL;
    extern "advapi32" fn GetTokenInformation(
        TokenHandle: W.HANDLE,
        TokenInformationClass: c_int,
        TokenInformation: ?*anyopaque,
        TokenInformationLength: W.DWORD,
        ReturnLength: *W.DWORD,
    ) callconv(.winapi) W.BOOL;
    extern "advapi32" fn ConvertSidToStringSidW(
        Sid: *anyopaque,
        StringSid: *?[*:0]u16,
    ) callconv(.winapi) W.BOOL;
    extern "advapi32" fn ConvertStringSecurityDescriptorToSecurityDescriptorW(
        StringSecurityDescriptor: [*:0]const u16,
        StringSDRevision: W.DWORD,
        SecurityDescriptor: *?*anyopaque,
        SecurityDescriptorSize: ?*W.DWORD,
    ) callconv(.winapi) W.BOOL;

    /// A fresh manual-reset event for an overlapped operation. `Stream` caches
    /// one per direction (`EventSlot`, T3026); the listener's accept uses one
    /// per call.
    fn overlappedEvent() !W.HANDLE {
        return k32.CreateEventExW(null, null, CREATE_EVENT_MANUAL_RESET, EVENT_ALL_ACCESS) orelse
            error.EventCreateFailed;
    }

    /// Whether a failed overlapped pipe op means "the lane is dead" (map to
    /// EOF/0) rather than a real error. `OPERATION_ABORTED` is our own
    /// `close`'s CancelIoEx landing; `INVALID_HANDLE` is the close-race where
    /// the handle went away between the flag check and the syscall.
    fn isDeadLane(err: W.Win32Error) bool {
        return switch (err) {
            .BROKEN_PIPE,
            .PIPE_NOT_CONNECTED,
            .NO_DATA,
            .OPERATION_ABORTED,
            .INVALID_HANDLE,
            .HANDLE_EOF,
            => true,
            else => false,
        };
    }

    /// Process-wide tallies of the events `Stream` caches (T3026). The unit
    /// tests read them to prove the cost is per CONNECTION, not per I/O, and
    /// that every cached event is closed exactly once.
    var stream_events_created: std.atomic.Value(usize) = .init(0);
    var stream_events_closed: std.atomic.Value(usize) = .init(0);

    /// One cached overlapped event per direction, per stream (T3026).
    ///
    /// Before this every `ReadFile`/`WriteFile` created and closed its own
    /// event: two extra syscalls per I/O, measured at ~0.85 s of the agent
    /// family's CPU over a 64 MB flood (T3159). The slot holds the idle event;
    /// an operation TAKES it (atomic swap to null), so two operations can never
    /// share a wait state. A caller that finds the slot empty - a second
    /// concurrent writer, which the callers' own serialisation should prevent
    /// but which this module does not rely on - gets a fresh one-shot event,
    /// exactly the old behaviour. `ReadFile`/`WriteFile` reset the event when
    /// they start the operation, so a reused event needs no `ResetEvent`.
    ///
    /// Lifetime: `close` and a finishing operation both release through
    /// `swap(null)`, so each event is closed exactly once whichever of them
    /// runs last. An operation still parked on its event when `close` runs is
    /// woken by `CancelIoEx`, sees `closed`, and closes the event itself.
    const EventSlot = struct {
        ev: std.atomic.Value(?W.HANDLE) = .init(null),

        /// The event for one operation: the slot's idle one, or a fresh one
        /// when the slot is empty (first use, or a concurrent operation holds
        /// it). Either way `give` hands it back.
        fn take(self: *EventSlot) !W.HANDLE {
            if (self.ev.swap(null, .acq_rel)) |ev| return ev;
            const ev = try overlappedEvent();
            _ = stream_events_created.fetchAdd(1, .monotonic);
            return ev;
        }

        /// Return `ev` to the slot, or close it when the slot was refilled
        /// meanwhile (the loser of a concurrent pair stays one-shot).
        fn give(self: *EventSlot, ev: W.HANDLE, closed: *const std.atomic.Value(bool)) void {
            if (self.ev.cmpxchgStrong(null, ev, .acq_rel, .acquire) != null) {
                closeEvent(ev);
                return;
            }
            // `close` may have drained the slot before the put-back landed;
            // re-check so the event is not stranded on a dead stream.
            if (closed.load(.acquire)) self.drain();
        }

        fn drain(self: *EventSlot) void {
            if (self.ev.swap(null, .acq_rel)) |ev| closeEvent(ev);
        }

        fn closeEvent(ev: W.HANDLE) void {
            W.CloseHandle(ev);
            _ = stream_events_closed.fetchAdd(1, .monotonic);
        }
    };

    const Stream = struct {
        handle: W.HANDLE,
        closed: std.atomic.Value(bool) = .{ .raw = false },
        read_event: EventSlot = .{},
        write_event: EventSlot = .{},

        /// Wrap an already-connected overlapped pipe handle (either end).
        pub fn init(handle: W.HANDLE) Stream {
            return .{ .handle = handle };
        }

        /// Allocate a heap `PipeStream` over `handle`. Freed by the caller via
        /// `destroy` (after `close`).
        pub fn create(alloc: Allocator, handle: W.HANDLE) !*Stream {
            const self = try alloc.create(Stream);
            self.* = Stream.init(handle);
            return self;
        }

        pub fn destroy(self: *Stream, alloc: Allocator) void {
            alloc.destroy(self);
        }

        // --- Shared byte ops (both vtable flavours) --------------------------

        fn readImpl(self: *Stream, buf: []u8) anyerror!usize {
            if (self.closed.load(.acquire)) return 0;
            if (buf.len == 0) return 0;

            const ev = try self.read_event.take();
            defer self.read_event.give(ev, &self.closed);
            var ov = std.mem.zeroes(W.OVERLAPPED);
            ov.hEvent = ev;

            var n: W.DWORD = 0;
            const len: W.DWORD = @intCast(@min(buf.len, std.math.maxInt(W.DWORD)));
            if (k32.ReadFile(self.handle, buf.ptr, len, &n, &ov) != 0) return n;
            switch (W.GetLastError()) {
                .IO_PENDING => {},
                else => |err| return if (isDeadLane(err)) 0 else error.PipeReadFailed,
            }
            // GetOverlappedResult with bWait waits on `ov.hEvent` (non-null), so
            // it completes even if `close` raced the handle away meanwhile —
            // CancelIoEx (or the CloseHandle-cancels-pending-I/O path) always
            // signals the event.
            if (k32.GetOverlappedResult(self.handle, &ov, &n, W.TRUE) == 0) {
                const err = W.GetLastError();
                return if (isDeadLane(err)) 0 else error.PipeReadFailed;
            }
            return n;
        }

        fn writeImpl(self: *Stream, bytes: []const u8) anyerror!usize {
            if (self.closed.load(.acquire)) return 0;
            if (bytes.len == 0) return 0;

            const ev = try self.write_event.take();
            defer self.write_event.give(ev, &self.closed);
            var ov = std.mem.zeroes(W.OVERLAPPED);
            ov.hEvent = ev;

            var n: W.DWORD = 0;
            const len: W.DWORD = @intCast(@min(bytes.len, std.math.maxInt(W.DWORD)));
            if (k32.WriteFile(self.handle, bytes.ptr, len, &n, &ov) != 0) return n;
            switch (W.GetLastError()) {
                .IO_PENDING => {},
                // A dead/reset peer (or our own close racing in) is a closed
                // lane: surface 0 so `writeAll` yields `error.WriteZero`.
                else => |err| return if (isDeadLane(err)) 0 else error.PipeWriteFailed,
            }
            if (k32.GetOverlappedResult(self.handle, &ov, &n, W.TRUE) == 0) {
                const err = W.GetLastError();
                return if (isDeadLane(err)) 0 else error.PipeWriteFailed;
            }
            return n;
        }

        /// Idempotent. `CancelIoEx` completes any parked overlapped read/write
        /// with `OPERATION_ABORTED` (→ EOF/0); closing the handle then also
        /// breaks the PEER's reads (`BROKEN_PIPE` → its EOF). Safe to call
        /// concurrently with a blocked read (the `Stream` contract).
        fn closeImpl(self: *Stream) void {
            if (self.closed.swap(true, .acq_rel)) return;
            _ = k32.CancelIoEx(self.handle, null);
            W.CloseHandle(self.handle);
            // Idle cached events go now; one held by an operation still
            // unwinding from the cancel is closed by that operation (T3026).
            self.read_event.drain();
            self.write_event.drain();
        }

        // --- server.Stream adapter (agent side) ------------------------------

        pub fn serverStream(self: *Stream) server.Stream {
            return .{ .ctx = self, .vtable = &server_vtable };
        }

        const server_vtable: server.Stream.VTable = .{
            .read = serverRead,
            .write = serverWrite,
            .close = closeFn,
        };
        fn serverRead(ctx: *anyopaque, buf: []u8) anyerror!usize {
            return readImpl(@ptrCast(@alignCast(ctx)), buf);
        }
        fn serverWrite(ctx: *anyopaque, bytes: []const u8) anyerror!usize {
            return writeImpl(@ptrCast(@alignCast(ctx)), bytes);
        }

        // --- connection.Stream adapter (client side) -------------------------

        pub fn connectionStream(self: *Stream) connection.Stream {
            return .{ .ctx = self, .vtable = &connection_vtable };
        }

        const connection_vtable: connection.Stream.VTable = .{
            .read = connRead,
            .write = connWrite,
            .close = closeFn,
        };
        fn connRead(ctx: *anyopaque, buf: []u8) anyerror!usize {
            return readImpl(@ptrCast(@alignCast(ctx)), buf);
        }
        fn connWrite(ctx: *anyopaque, bytes: []const u8) anyerror!usize {
            return writeImpl(@ptrCast(@alignCast(ctx)), bytes);
        }

        /// Shared close for both vtables.
        fn closeFn(ctx: *anyopaque) void {
            closeImpl(@ptrCast(@alignCast(ctx)));
        }
    };

    const Listener = struct {
        alloc: Allocator,
        name_w: [:0]u16,
        /// Owner-only security descriptor (LocalFree'd in deinit). Null means
        /// construction failed and instances fall back to the default DACL —
        /// still creator-writable-only, same fallback as IpcServer.
        sd: ?*anyopaque,
        /// The created-but-not-yet-connected instance the next accept() waits
        /// on. INVALID_HANDLE_VALUE if the last replacement creation failed
        /// (accept() re-creates it).
        next: W.HANDLE,

        pub const BindError = error{ AlreadyListening, BindFailed, OutOfMemory };

        /// Claim `name` (full `\\.\pipe\...` path): create the FIRST instance
        /// with FILE_FLAG_FIRST_PIPE_INSTANCE so a taken name fails with
        /// `AlreadyListening` — binding doubles as the liveness probe (the
        /// analog of `probeUnixAlive`: a live agent owns the name; a dead
        /// one's pipe simply stops existing).
        pub fn bind(alloc: Allocator, name: []const u8) BindError!Listener {
            const name_w = std.unicode.wtf8ToWtf16LeAllocZ(alloc, name) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return error.BindFailed,
            };
            errdefer alloc.free(name_w);

            // Best-effort owner-only DACL; fall back to the default DACL
            // rather than refusing to serve (IpcServer precedent).
            const sd = ownerOnlyDescriptor(alloc) catch null;
            errdefer if (sd) |p| {
                _ = LocalFree(p);
            };

            const first = try createInstance(name_w, sd, true);
            return .{ .alloc = alloc, .name_w = name_w, .sd = sd, .next = first };
        }

        /// Cancel an `accept()` parked on another thread: its
        /// `ConnectNamedPipe` completes aborted, so `accept` drops and
        /// replaces the pending instance and returns `AcceptFailed`. A cancel
        /// that lands before the wait starts cancels nothing, so a caller that
        /// must see the accepter leave repeats it until it has (T1505).
        pub fn cancelAccept(self: *Listener) void {
            const pending = @atomicLoad(W.HANDLE, &self.next, .acquire);
            if (pending != W.INVALID_HANDLE_VALUE) _ = k32.CancelIoEx(pending, null);
        }

        pub fn deinit(self: *Listener) void {
            if (self.next != W.INVALID_HANDLE_VALUE) W.CloseHandle(self.next);
            if (self.sd) |p| _ = LocalFree(p);
            self.alloc.free(self.name_w);
            self.* = undefined;
        }

        /// Block until a client connects. Returns the CONNECTED instance
        /// handle (caller owns it — wrap in a `PipeStream`) and pre-creates
        /// the replacement instance so the name stays bound. A transient
        /// failure returns an error; the caller's accept loop should log and
        /// retry (accept() re-creates a missing instance on entry).
        pub fn accept(self: *Listener) !W.HANDLE {
            // Re-create the pending instance if the last replacement failed.
            if (self.next == W.INVALID_HANDLE_VALUE) {
                self.next = try createInstance(self.name_w, self.sd, false);
            }
            const inst = self.next;

            const ev = try overlappedEvent();
            defer W.CloseHandle(ev);
            var ov = std.mem.zeroes(W.OVERLAPPED);
            ov.hEvent = ev;

            if (ConnectNamedPipe(inst, &ov) == 0) {
                switch (W.GetLastError()) {
                    .IO_PENDING => {
                        var n: W.DWORD = 0;
                        if (k32.GetOverlappedResult(inst, &ov, &n, W.TRUE) == 0) {
                            switch (W.GetLastError()) {
                                // Client connected in the create→connect gap.
                                .PIPE_CONNECTED => {},
                                else => return self.dropPending(inst),
                            }
                        }
                    },
                    // Client connected in the create→connect gap.
                    .PIPE_CONNECTED => {},
                    else => return self.dropPending(inst),
                }
            }

            // Replace BEFORE returning so a client dialing between accepts
            // finds an instance (PIPE_BUSY at worst — dialHandle retries).
            self.next = createInstance(self.name_w, self.sd, false) catch W.INVALID_HANDLE_VALUE;
            return inst;
        }

        /// A pending instance whose `ConnectNamedPipe` failed is DEAD, and
        /// reusing it wedges the listener for good (T975).
        ///
        /// The shape that produces one: a client OPENS the instance and gives
        /// up before the server gets around to `accept()` — exactly what the
        /// app's bounded dial does while a starting agent is still adopting
        /// holders. The instance is then in the closing state, so every later
        /// `ConnectNamedPipe` on that handle fails with the same error; the old
        /// code returned `AcceptFailed` and left the handle in `next`, so the
        /// daemon's accept loop retried the same corpse forever — 10 log lines a
        /// second and not one connection served again for the life of the
        /// process. It is not recoverable by waiting, and it took the whole
        /// session layout with it after a reboot: the app's first dial poisoned
        /// the very agent it had just spawned.
        ///
        /// So the broken instance is dropped and replaced. The replacement is
        /// created BEFORE the close so the pipe NAME never goes unbound (a
        /// dialer in that gap would see FileNotFound, which reads as "no agent"
        /// rather than "try again"). The caller still sees `AcceptFailed` and
        /// still backs off — the difference is that the next accept waits on a
        /// healthy instance.
        fn dropPending(self: *Listener, inst: W.HANDLE) error{AcceptFailed} {
            self.next = createInstance(self.name_w, self.sd, false) catch W.INVALID_HANDLE_VALUE;
            _ = DisconnectNamedPipe(inst);
            W.CloseHandle(inst);
            return error.AcceptFailed;
        }

        fn createInstance(name_w: [:0]const u16, sd: ?*anyopaque, first: bool) BindError!W.HANDLE {
            var sa: W.SECURITY_ATTRIBUTES = .{
                .nLength = @sizeOf(W.SECURITY_ATTRIBUTES),
                .lpSecurityDescriptor = sd,
                .bInheritHandle = W.FALSE,
            };
            const open_mode: W.DWORD = W.PIPE_ACCESS_DUPLEX | W.FILE_FLAG_OVERLAPPED |
                (if (first) FILE_FLAG_FIRST_PIPE_INSTANCE else 0);
            const h = k32.CreateNamedPipeW(
                name_w.ptr,
                open_mode,
                W.PIPE_TYPE_BYTE | W.PIPE_READMODE_BYTE | W.PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
                PIPE_UNLIMITED_INSTANCES,
                64 * 1024,
                64 * 1024,
                0,
                if (sd != null) &sa else null,
            );
            if (h == W.INVALID_HANDLE_VALUE) {
                return switch (W.GetLastError()) {
                    // With FIRST_PIPE_INSTANCE, a taken name comes back as
                    // ACCESS_DENIED (or PIPE_BUSY on some paths).
                    .ACCESS_DENIED, .PIPE_BUSY => error.AlreadyListening,
                    else => error.BindFailed,
                };
            }
            return h;
        }
    };

    fn dialHandle(alloc: Allocator, name: []const u8) !W.HANDLE {
        return win.dialHandleWithin(alloc, name, default_busy_budget_ms);
    }

    fn dialHandleWithin(alloc: Allocator, name: []const u8, budget_ms: u32) !W.HANDLE {
        const name_w = try std.unicode.wtf8ToWtf16LeAllocZ(alloc, name);
        defer alloc.free(name_w);

        // The listener replaces its instance right after each accept; the gap
        // shows up as PIPE_BUSY, so wait for a free instance with a bounded
        // retry (the `os/ipc_client.zig` connect pattern). The budget is spent
        // in one `WaitNamedPipeW` slice per attempt, capped at a second each so
        // a caller with a large budget still notices a pipe that frees up early.
        var spent: u32 = 0;
        while (true) {
            const h = k32.CreateFileW(
                name_w.ptr,
                W.GENERIC_READ | W.GENERIC_WRITE,
                0,
                null,
                W.OPEN_EXISTING,
                W.FILE_FLAG_OVERLAPPED,
                null,
            );
            if (h != W.INVALID_HANDLE_VALUE) return h;
            switch (W.GetLastError()) {
                .PIPE_BUSY => {
                    if (spent >= budget_ms) return error.ConnectionRefused;
                    const slice = @min(budget_ms - spent, 1000);
                    _ = WaitNamedPipeW(name_w.ptr, slice);
                    spent += slice;
                },
                // Nothing is listening: a dead pipe name stops existing.
                .FILE_NOT_FOUND, .PATH_NOT_FOUND => return error.FileNotFound,
                else => return error.ConnectionRefused,
            }
        }
    }

    /// Build an owner-only security descriptor via SDDL: protected DACL with a
    /// single GENERIC_ALL ACE for the current user's SID (the IpcServer.zig
    /// pattern — this DACL is the Windows stand-in for the unix listener's
    /// SO_PEERCRED same-uid gate). Caller LocalFrees the result.
    fn ownerOnlyDescriptor(alloc: Allocator) !*anyopaque {
        var token: W.HANDLE = undefined;
        if (OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token) == 0)
            return error.TokenOpenFailed;
        defer W.CloseHandle(token);

        var needed: W.DWORD = 0;
        _ = GetTokenInformation(token, TokenUser, null, 0, &needed);
        if (needed == 0) return error.TokenInfoFailed;
        const buf = try alloc.alignedAlloc(
            u8,
            std.mem.Alignment.fromByteUnits(@alignOf(TOKEN_USER)),
            needed,
        );
        defer alloc.free(buf);
        if (GetTokenInformation(token, TokenUser, buf.ptr, needed, &needed) == 0)
            return error.TokenInfoFailed;
        const user: *const TOKEN_USER = @ptrCast(buf.ptr);

        var sid_str: ?[*:0]u16 = null;
        if (ConvertSidToStringSidW(user.User.Sid, &sid_str) == 0)
            return error.SidConversionFailed;
        defer _ = LocalFree(sid_str);
        const sid = std.mem.span(sid_str.?);

        // D: DACL, P: protected (no inheritance), A: allow, GA: GENERIC_ALL.
        var sddl_buf: [128]u16 = undefined;
        const prefix = std.unicode.utf8ToUtf16LeStringLiteral("D:P(A;;GA;;;");
        const suffix = std.unicode.utf8ToUtf16LeStringLiteral(")");
        if (prefix.len + sid.len + suffix.len + 1 > sddl_buf.len)
            return error.SidConversionFailed;
        @memcpy(sddl_buf[0..prefix.len], prefix);
        @memcpy(sddl_buf[prefix.len..][0..sid.len], sid);
        @memcpy(sddl_buf[prefix.len + sid.len ..][0..suffix.len], suffix);
        sddl_buf[prefix.len + sid.len + suffix.len] = 0;
        const sddl: [*:0]const u16 = @ptrCast(&sddl_buf);

        var sd: ?*anyopaque = null;
        if (ConvertStringSecurityDescriptorToSecurityDescriptorW(
            sddl,
            SDDL_REVISION_1,
            &sd,
            null,
        ) == 0) return error.DescriptorConversionFailed;
        return sd.?;
    }
};

// =============================================================================
// Tests — a real loopback named-pipe pair (no mock; exercises listener + dial +
// overlapped read/write/close). Windows-only; POSIX skips.
// =============================================================================

const testing = std.testing;
const test_util = @import("test_util.zig");

/// The unblock half of a test's accepter guard (T1505). A test that fails
/// between spawning its accepter and joining it leaves that thread parked in
/// `accept()`, writing into an `Accepter` on the failing test's stack; joining
/// it without this turns the reported failure into a hang. Cancels until the
/// accepter says it has left `run`.
fn unparkAccepter(listener: *PipeListener, done: *const std.atomic.Value(bool)) void {
    while (!done.load(.acquire)) {
        listener.cancelAccept();
        std.Thread.sleep(5 * std.time.ns_per_ms);
    }
}

/// A unique-per-process pipe name for one test.
fn testPipeName(buf: []u8, tag: []const u8) ![]const u8 {
    const pid: u32 = if (builtin.os.tag == .windows)
        std.os.windows.GetCurrentProcessId()
    else
        0;
    return std.fmt.bufPrint(buf, "\\\\.\\pipe\\gztt-pstest-{s}-{d}", .{ tag, pid });
}

test "PipeStream: round-trips bytes over a real loopback pipe" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    const alloc = testing.allocator;

    var nbuf: [128]u8 = undefined;
    const name = try testPipeName(&nbuf, "rt");

    var listener = try PipeListener.bind(alloc, name);
    defer listener.deinit();

    const Accepter = struct {
        listener: *PipeListener,
        handle: std.os.windows.HANDLE = undefined,
        err: ?anyerror = null,
        done: std.atomic.Value(bool) = .init(false),
        fn run(self: *@This()) void {
            defer self.done.store(true, .release);
            self.handle = self.listener.accept() catch |e| {
                self.err = e;
                return;
            };
        }
    };
    var accepter = Accepter{ .listener = &listener };
    const t = try std.Thread.spawn(.{}, Accepter.run, .{&accepter});
    var t_joined = false;
    errdefer if (!t_joined) {
        unparkAccepter(&listener, &accepter.done);
        t.join();
    };

    const client_h = try dialHandle(alloc, name);
    t.join();
    t_joined = true;
    try testing.expect(accepter.err == null);

    var a = PipeStream.init(accepter.handle); // agent end
    var b = PipeStream.init(client_h); // client end
    defer a.serverStream().close();
    defer b.connectionStream().close();

    const sa = a.serverStream();
    const sb = b.connectionStream();

    try sa.writeAll("hello-pipe");
    var buf: [64]u8 = undefined;
    var total: usize = 0;
    while (total < "hello-pipe".len) {
        const n = try sb.read(buf[total..]);
        try testing.expect(n > 0);
        total += n;
    }
    try testing.expectEqualStrings("hello-pipe", buf[0..total]);

    // Reverse direction too.
    try sb.writeAll("pong");
    total = 0;
    while (total < "pong".len) {
        const n = try sa.read(buf[total..]);
        try testing.expect(n > 0);
        total += n;
    }
    try testing.expectEqualStrings("pong", buf[0..total]);
}

test "PipeStream: peer close surfaces as EOF (read returns 0)" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    const alloc = testing.allocator;

    var nbuf: [128]u8 = undefined;
    const name = try testPipeName(&nbuf, "eof");

    var listener = try PipeListener.bind(alloc, name);
    defer listener.deinit();

    const Accepter = struct {
        listener: *PipeListener,
        handle: std.os.windows.HANDLE = undefined,
        done: std.atomic.Value(bool) = .init(false),
        fn run(self: *@This()) void {
            defer self.done.store(true, .release);
            self.handle = self.listener.accept() catch return;
        }
    };
    var accepter = Accepter{ .listener = &listener };
    const t = try std.Thread.spawn(.{}, Accepter.run, .{&accepter});
    var t_joined = false;
    errdefer if (!t_joined) {
        unparkAccepter(&listener, &accepter.done);
        t.join();
    };
    const client_h = try dialHandle(alloc, name);
    t.join();
    t_joined = true;

    var a = PipeStream.init(accepter.handle);
    var b = PipeStream.init(client_h);
    defer b.connectionStream().close();

    // Close side a; side b's next read must observe EOF (0), not an error.
    a.serverStream().close();

    var buf: [64]u8 = undefined;
    const n = try b.connectionStream().read(&buf);
    try testing.expectEqual(@as(usize, 0), n);
}

test "PipeStream: close unblocks a blocked read" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    const alloc = testing.allocator;

    var nbuf: [128]u8 = undefined;
    const name = try testPipeName(&nbuf, "unblk");

    var listener = try PipeListener.bind(alloc, name);
    defer listener.deinit();

    const Accepter = struct {
        listener: *PipeListener,
        handle: std.os.windows.HANDLE = undefined,
        done: std.atomic.Value(bool) = .init(false),
        fn run(self: *@This()) void {
            defer self.done.store(true, .release);
            self.handle = self.listener.accept() catch return;
        }
    };
    var accepter = Accepter{ .listener = &listener };
    const at = try std.Thread.spawn(.{}, Accepter.run, .{&accepter});
    var at_joined = false;
    errdefer if (!at_joined) {
        unparkAccepter(&listener, &accepter.done);
        at.join();
    };
    const client_h = try dialHandle(alloc, name);
    at.join();
    at_joined = true;

    const a = try PipeStream.create(alloc, accepter.handle);
    defer a.destroy(alloc);
    var b = PipeStream.init(client_h);
    defer b.connectionStream().close();

    const Reader = struct {
        s: *PipeStream,
        got_eof: bool = false,
        fn run(self: *@This()) void {
            var buf: [16]u8 = undefined;
            const n = self.s.serverStream().read(&buf) catch 0;
            self.got_eof = (n == 0);
        }
    };
    var r = Reader{ .s = a };
    const t = try std.Thread.spawn(.{}, Reader.run, .{&r});
    // Give the reader a moment to park in the overlapped wait, then close
    // from this thread — CancelIoEx must complete it with EOF.
    std.Thread.sleep(20 * std.time.ns_per_ms);
    a.serverStream().close();
    t.join();
    try testing.expect(r.got_eof);
}

test "PipeListener: binding a taken name fails with AlreadyListening" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    const alloc = testing.allocator;

    var nbuf: [128]u8 = undefined;
    const name = try testPipeName(&nbuf, "taken");

    var listener = try PipeListener.bind(alloc, name);
    defer listener.deinit();

    try testing.expectError(error.AlreadyListening, PipeListener.bind(alloc, name));
}

test "dialHandle: connecting to a nonexistent pipe fails with FileNotFound" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    var nbuf: [128]u8 = undefined;
    const name = try testPipeName(&nbuf, "nope");
    try testing.expectError(error.FileNotFound, dialHandle(testing.allocator, name));
}

/// A single-instance pipe server, so its one instance can be OCCUPIED and every
/// further dial gets PIPE_BUSY. `PipeListener` cannot produce that state (it
/// pre-creates its replacement instance), but the pty holder's listener can —
/// which is the shape `shutdownOrphan` probes (T1593).
fn busyPipeServer(name: []const u8) !std.os.windows.HANDLE {
    var wbuf: [256]u16 = undefined;
    const n = try std.unicode.wtf8ToWtf16Le(&wbuf, name);
    wbuf[n] = 0;
    const W = std.os.windows;
    const h = W.kernel32.CreateNamedPipeW(
        @ptrCast(&wbuf),
        W.PIPE_ACCESS_DUPLEX,
        W.PIPE_TYPE_BYTE | W.PIPE_READMODE_BYTE | W.PIPE_WAIT,
        1, // nMaxInstances: exactly one, so a second dialer sees PIPE_BUSY
        4096,
        4096,
        0,
        null,
    );
    if (h == W.INVALID_HANDLE_VALUE) return error.BindFailed;
    return h;
}

test "dialHandleWithin: a busy pipe refuses immediately at a zero budget" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    const alloc = testing.allocator;

    var nbuf: [128]u8 = undefined;
    const name = try testPipeName(&nbuf, "busy0");

    const srv = try busyPipeServer(name);
    defer std.os.windows.CloseHandle(srv);

    // Occupy the single instance.
    const occupant = try dialHandle(alloc, name);
    defer std.os.windows.CloseHandle(occupant);

    var timer = try std.time.Timer.start();
    try testing.expectError(
        error.ConnectionRefused,
        dialHandleWithin(alloc, name, 0),
    );
    // The point of the budget is the WALL CLOCK, not the error: the default
    // path spends ten seconds here, serially, before the agent can listen.
    try testing.expect(timer.read() / std.time.ns_per_ms < 500);
}

test "dialHandleWithin: a busy pipe is waited for up to the budget" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    const alloc = testing.allocator;

    var nbuf: [128]u8 = undefined;
    const name = try testPipeName(&nbuf, "busyN");

    const srv = try busyPipeServer(name);
    defer std.os.windows.CloseHandle(srv);

    const occupant = try dialHandle(alloc, name);
    defer std.os.windows.CloseHandle(occupant);

    var timer = try std.time.Timer.start();
    try testing.expectError(
        error.ConnectionRefused,
        dialHandleWithin(alloc, name, 300),
    );
    const ms = timer.read() / std.time.ns_per_ms;
    try testing.expect(ms >= 250); // it really waited
    try testing.expect(ms < 2_000); // and it really stopped
}

test "PipeListener: serves multiple concurrent client connections" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    const alloc = testing.allocator;

    var nbuf: [128]u8 = undefined;
    const name = try testPipeName(&nbuf, "multi");

    var listener = try PipeListener.bind(alloc, name);
    defer listener.deinit();

    const Accepter = struct {
        listener: *PipeListener,
        handles: [2]std.os.windows.HANDLE = undefined,
        err: ?anyerror = null,
        done: std.atomic.Value(bool) = .init(false),
        fn run(self: *@This()) void {
            defer self.done.store(true, .release);
            for (&self.handles) |*h| {
                h.* = self.listener.accept() catch |e| {
                    self.err = e;
                    return;
                };
            }
        }
    };
    var accepter = Accepter{ .listener = &listener };
    const t = try std.Thread.spawn(.{}, Accepter.run, .{&accepter});
    var t_joined = false;
    errdefer if (!t_joined) {
        unparkAccepter(&listener, &accepter.done);
        t.join();
    };

    const c1 = try dialHandle(alloc, name);
    const c2 = try dialHandle(alloc, name);
    t.join();
    t_joined = true;
    try testing.expect(accepter.err == null);

    // Both server ends must round-trip independently.
    var s1 = PipeStream.init(accepter.handles[0]);
    var s2 = PipeStream.init(accepter.handles[1]);
    var k1 = PipeStream.init(c1);
    var k2 = PipeStream.init(c2);
    defer s1.serverStream().close();
    defer s2.serverStream().close();
    defer k1.connectionStream().close();
    defer k2.connectionStream().close();

    try k1.connectionStream().writeAll("one");
    try k2.connectionStream().writeAll("two");

    var buf: [8]u8 = undefined;
    var total: usize = 0;
    while (total < 3) total += try s1.serverStream().read(buf[total..]);
    try testing.expectEqualStrings("one", buf[0..3]);
    total = 0;
    while (total < 3) total += try s2.serverStream().read(buf[total..]);
    try testing.expectEqualStrings("two", buf[0..3]);
}

test "PipeListener: a client that vanishes before accept() does not wedge the listener" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    const alloc = testing.allocator;

    var nbuf: [128]u8 = undefined;
    const name = try testPipeName(&nbuf, "abort");

    var listener = try PipeListener.bind(alloc, name);
    defer listener.deinit();

    // The poison (T975): a client OPENS the pending instance and gives up
    // before the server ever calls accept(). That is what the app's bounded
    // dial does to an agent still busy adopting holders — and it used to end
    // the listener's life: `ConnectNamedPipe` on the half-closed instance
    // failed forever, the handle stayed in `next`, and the daemon spun on the
    // same corpse without serving one more connection.
    const doomed = try dialHandle(alloc, name);
    std.os.windows.CloseHandle(doomed);

    // The accept loop is the daemon's — log, back off, retry — but bounded, so
    // a regression fails the test instead of hanging the lane.
    const Accepter = struct {
        listener: *PipeListener,
        served: bool = false,
        done: std.atomic.Value(bool) = .init(false),
        // Set by the failing test's guard so the retry loop leaves at its
        // next cancelled accept instead of running out the liveness bound.
        quit: std.atomic.Value(bool) = .init(false),
        fn run(self: *@This()) void {
            defer self.done.store(true, .release);
            // Bounded on the WALL CLOCK, not on an attempt count (T738). An
            // attempt budget measures how many times this thread got to try,
            // which is a different amount of time on every box and under every
            // load — the shape that made `connection.zig`'s drain flake (T472).
            // The shared liveness bound is an upper bound on a hang, not a
            // performance assertion, so a slow box cannot spend it.
            var timer = std.time.Timer.start() catch return;
            while (timer.read() < test_util.liveness_ns and !self.quit.load(.acquire)) {
                const h = self.listener.accept() catch {
                    std.Thread.sleep(50 * std.time.ns_per_ms);
                    continue;
                };
                var s = PipeStream.init(h);
                var buf: [8]u8 = undefined;
                const n = s.serverStream().read(&buf) catch 0;
                s.serverStream().close();
                if (n == 2 and std.mem.eql(u8, buf[0..2], "hi")) {
                    self.served = true;
                    return;
                }
            }
        }
    };
    var accepter = Accepter{ .listener = &listener };
    const t = try std.Thread.spawn(.{}, Accepter.run, .{&accepter});
    var t_joined = false;
    errdefer if (!t_joined) {
        accepter.quit.store(true, .release);
        unparkAccepter(&listener, &accepter.done);
        t.join();
    };

    const client_h = try dialHandle(alloc, name);
    var client = PipeStream.init(client_h);
    // Runs before the guard above: the accepter may be parked in a read on
    // this client's server end, which only the client closing ends.
    errdefer client.connectionStream().close();
    try client.connectionStream().writeAll("hi");
    t.join();
    t_joined = true;
    client.connectionStream().close();

    try testing.expect(accepter.served);
}

/// A connected (agent end, client end) handle pair on a fresh test pipe.
fn testConnectedPair(alloc: Allocator, listener: *PipeListener, name: []const u8) ![2]std.os.windows.HANDLE {
    const Accepter = struct {
        listener: *PipeListener,
        handle: std.os.windows.HANDLE = undefined,
        err: ?anyerror = null,
        done: std.atomic.Value(bool) = .init(false),
        fn run(self: *@This()) void {
            defer self.done.store(true, .release);
            self.handle = self.listener.accept() catch |e| {
                self.err = e;
                return;
            };
        }
    };
    var accepter = Accepter{ .listener = listener };
    // thread-stack-audit: test helper thread, test-only (T3075)
    const t = try std.Thread.spawn(.{}, Accepter.run, .{&accepter});
    const client_h = dialHandle(alloc, name) catch |e| {
        unparkAccepter(listener, &accepter.done);
        t.join();
        return e;
    };
    t.join();
    if (accepter.err) |e| {
        std.os.windows.CloseHandle(client_h);
        return e;
    }
    return .{ accepter.handle, client_h };
}

test "PipeStream: overlapped events are per connection, not per read or write (T3026)" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    const alloc = testing.allocator;

    var nbuf: [128]u8 = undefined;
    const name = try testPipeName(&nbuf, "evcache");
    var listener = try PipeListener.bind(alloc, name);
    defer listener.deinit();
    const hs = try testConnectedPair(alloc, &listener, name);

    const created0 = win.stream_events_created.load(.acquire);
    const closed0 = win.stream_events_closed.load(.acquire);

    var a = PipeStream.init(hs[0]);
    var b = PipeStream.init(hs[1]);
    {
        errdefer a.serverStream().close();
        errdefer b.connectionStream().close();
        const sa = a.serverStream();
        const sb = b.connectionStream();
        var buf: [16]u8 = undefined;
        for (0..500) |_| {
            try sa.writeAll("ping");
            var got: usize = 0;
            while (got < 4) {
                const n = try sb.read(buf[got..4]);
                try testing.expect(n > 0);
                got += n;
            }
            try sb.writeAll("pong");
            got = 0;
            while (got < 4) {
                const n = try sa.read(buf[got..4]);
                try testing.expect(n > 0);
                got += n;
            }
        }
    }
    // 2000 operations; one read event and one write event per stream. The
    // per-I/O shape this replaced created 2000.
    try testing.expectEqual(@as(usize, 4), win.stream_events_created.load(.acquire) - created0);

    a.serverStream().close();
    b.connectionStream().close();
    try testing.expectEqual(
        win.stream_events_created.load(.acquire) - created0,
        win.stream_events_closed.load(.acquire) - closed0,
    );
}

test "PipeStream: concurrent writers on one stream each get their own event, and close frees them all (T3026)" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    const alloc = testing.allocator;

    var nbuf: [128]u8 = undefined;
    const name = try testPipeName(&nbuf, "evconc");
    var listener = try PipeListener.bind(alloc, name);
    defer listener.deinit();
    const hs = try testConnectedPair(alloc, &listener, name);

    const created0 = win.stream_events_created.load(.acquire);
    const closed0 = win.stream_events_closed.load(.acquire);

    var a = PipeStream.init(hs[0]);
    var b = PipeStream.init(hs[1]);

    const writers = 4;
    const per_writer = 200;
    const Writer = struct {
        s: *PipeStream,
        failed: bool = false,
        fn run(self: *@This()) void {
            for (0..per_writer) |_| {
                self.s.serverStream().writeAll("x") catch {
                    self.failed = true;
                    return;
                };
            }
        }
    };
    var ws: [writers]Writer = undefined;
    var ts: [writers]std.Thread = undefined;
    var spawned: usize = 0;
    for (&ws, 0..) |*w, i| {
        w.* = .{ .s = &a };
        ts[i] = std.Thread.spawn(.{}, Writer.run, .{w}) catch |e| {
            a.serverStream().close();
            b.connectionStream().close();
            for (ts[0..spawned]) |t| t.join();
            return e;
        };
        spawned = i + 1;
    }
    var joined = false;
    // An early return closes both ends first - that is what unparks a writer
    // blocked on a full pipe - and only then joins.
    errdefer if (!joined) {
        a.serverStream().close();
        b.connectionStream().close();
        for (ts[0..spawned]) |t| t.join();
    };

    // Drain every byte the writers send; a shared (corrupted) wait state
    // would lose or hang a write.
    var total: usize = 0;
    var buf: [256]u8 = undefined;
    while (total < writers * per_writer) {
        const n = try b.connectionStream().read(&buf);
        try testing.expect(n > 0);
        for (buf[0..n]) |c| try testing.expectEqual(@as(u8, 'x'), c);
        total += n;
    }
    for (ts[0..spawned]) |t| t.join();
    joined = true;
    for (ws) |w| try testing.expect(!w.failed);

    a.serverStream().close();
    b.connectionStream().close();
    // However the writers interleaved, nothing leaks: every event created
    // was closed, by `give` (a surplus one) or by `close` (the cached one).
    try testing.expectEqual(
        win.stream_events_created.load(.acquire) - created0,
        win.stream_events_closed.load(.acquire) - closed0,
    );
}

test "PipeStream: a read parked when close runs frees its cached event on the way out (T3026)" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    const alloc = testing.allocator;

    var nbuf: [128]u8 = undefined;
    const name = try testPipeName(&nbuf, "evpark");
    var listener = try PipeListener.bind(alloc, name);
    defer listener.deinit();
    const hs = try testConnectedPair(alloc, &listener, name);

    const created0 = win.stream_events_created.load(.acquire);
    const closed0 = win.stream_events_closed.load(.acquire);

    var a = PipeStream.init(hs[0]);
    var b = PipeStream.init(hs[1]);
    defer b.connectionStream().close();

    const Reader = struct {
        s: *PipeStream,
        got_eof: bool = false,
        fn run(self: *@This()) void {
            var rbuf: [16]u8 = undefined;
            const n = self.s.serverStream().read(&rbuf) catch 0;
            self.got_eof = (n == 0);
        }
    };
    var r = Reader{ .s = &a };
    const t = try std.Thread.spawn(.{}, Reader.run, .{&r});
    // Wait until the reader holds its event (created, slot empty), then close.
    var spins: usize = 0;
    while (win.stream_events_created.load(.acquire) == created0 and spins < 2000) : (spins += 1)
        std.Thread.sleep(1 * std.time.ns_per_ms);
    std.Thread.sleep(20 * std.time.ns_per_ms);
    a.serverStream().close();
    t.join();
    try testing.expect(r.got_eof);
    try testing.expectEqual(@as(usize, 1), win.stream_events_created.load(.acquire) - created0);
    try testing.expectEqual(@as(usize, 1), win.stream_events_closed.load(.acquire) - closed0);
}

test {
    testing.refAllDecls(@This());
}
