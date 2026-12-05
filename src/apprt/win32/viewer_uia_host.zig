//! The viewer host window's UI Automation provider when the page is
//! composition-hosted (T4080, `GHOZTTY_VIEWER_COMP=1`).
//!
//! ## Why an override, not the page's provider as the root
//!
//! A window-hosted web view answers UI Automation from its own child window.
//! A composition-hosted one keeps only a 0x0 `Chrome_WidgetWin_0` input
//! window under the host, which answers nothing itself. WebView2's provider
//! for the page (`ICoreWebView2CompositionController2::get_AutomationProvider`;
//! `ICoreWebView2Environment4::GetAutomationProviderForWindow` on that input
//! window hands back the very same object) declares itself an OVERRIDE
//! provider (`ProviderOptions` 0x2A: server side, override, COM threading).
//! Measured on 2026-12-04: returned straight from the host's `WM_GETOBJECT`
//! it is merged in but contributes nothing - no properties (E_NOTIMPL), no
//! children, no hit test, no focus - so a screen reader sees an empty pane.
//! The documented route (Environment4's reference: "host apps are expected to
//! implement IRawElementProviderHwndOverride") is this object: the host's
//! root provider, which UIA asks, for each child window under the host,
//! whether something overrides it - and for Chromium's window the answer is
//! the page.
//!
//! Everything else about the host element (its name, frame, the nav bar and
//! find bar windows) still comes from the HWND host provider UIA lays under
//! this one (`get_HostRawElementProvider`); this object adds nothing of its
//! own.
//!
//! ## Threading: why the page's provider goes through the GIT
//!
//! UIA calls `GetOverrideProviderForHwnd` on a worker thread of its own, and
//! WebView2 refuses `get_AutomationProvider` off the thread that made the
//! controller (0x802A000C, measured). So the pane fetches the provider on the
//! UI thread, the first time UIA asks the host's root (`WM_GETOBJECT`), and
//! registers it in COM's Global Interface Table; the override unmarshals it
//! for whichever thread is asking. Nothing on the worker thread touches the
//! pane: this object carries the host window, the GIT cookie and the pane id
//! for its log line, and nothing else.
//!
//! ## Lifetime
//!
//! A client may hold this object after the pane is gone: `detach` (UI thread)
//! revokes the cookie, after which no override is offered.
const std = @import("std");
const Allocator = std.mem.Allocator;

const w32 = @import("win32.zig");
const com = @import("com.zig");

const log = std.log.scoped(.viewer_pane);

const GUID = com.GUID;
const HRESULT = com.HRESULT;
const P = *anyopaque;

const E_NOINTERFACE: HRESULT = @bitCast(@as(u32, 0x8000_4002));

pub const IID_IRawElementProviderSimple: GUID = .{ .Data1 = 0xd6dd68d1, .Data2 = 0x86fd, .Data3 = 0x4332, .Data4 = .{ 0x86, 0x66, 0x9a, 0xbe, 0xde, 0xa2, 0xd2, 0x4c } };
// {1D5DF27C-8947-4425-B8D9-79787BB460B8}
pub const IID_IRawElementProviderHwndOverride: GUID = .{ .Data1 = 0x1d5df27c, .Data2 = 0x8947, .Data3 = 0x4425, .Data4 = .{ 0xb8, 0xd9, 0x79, 0x78, 0x7b, 0xb4, 0x60, 0xb8 } };

/// `ProviderOptions_ServerSideProvider`.
const ServerSideProvider: i32 = 0x2;

/// The window class Chromium keeps under a composition-hosted web view's
/// parent: its input window, the one the page's provider overrides.
pub const page_window_class = "Chrome_WidgetWin_0";

/// `VARIANT`: a tag, three reserved words, a union two pointers wide. Only
/// ever answered VT_EMPTY here.
const VARIANT = extern struct { vt: u16, r1: u16, r2: u16, r3: u16, raw: [2]usize };

extern "uiautomationcore" fn UiaHostProviderFromHwnd(hwnd: w32.HWND, out: *?*anyopaque) callconv(.winapi) HRESULT;
extern "uiautomationcore" fn UiaClientsAreListening() callconv(.winapi) w32.BOOL;

/// `SPI_GETSCREENREADER`.
const SPI_GETSCREENREADER: u32 = 0x0046;

/// Whether a screen reader is running (T4092): `SPI_GETSCREENREADER`, which
/// Narrator, NVDA and JAWS set, or the `viewer_comp.screen_reader_test_knob`
/// hook. See viewer_comp.zig's T4092 block for why this is the signal and
/// `uiaClientsListening` is not.
pub fn screenReaderActive(forced: bool) bool {
    if (forced) return true;
    var on: w32.BOOL = 0;
    if (w32.SystemParametersInfoW(SPI_GETSCREENREADER, 0, @ptrCast(&on), 0) == 0) return false;
    return on != 0;
}

/// `UiaClientsAreListening()`: logged beside the hosting choice, never
/// deciding it (true on an ordinary desktop with no assistive tool).
pub fn uiaClientsListening() bool {
    return UiaClientsAreListening() != 0;
}

// ------------------------------------------------- Global Interface Table

// {00000323-0000-0000-C000-000000000046}
const CLSID_StdGlobalInterfaceTable: GUID = .{ .Data1 = 0x00000323, .Data2 = 0, .Data3 = 0, .Data4 = .{ 0xC0, 0, 0, 0, 0, 0, 0, 0x46 } };
// {00000146-0000-0000-C000-000000000046}
const IID_IGlobalInterfaceTable: GUID = .{ .Data1 = 0x00000146, .Data2 = 0, .Data3 = 0, .Data4 = .{ 0xC0, 0, 0, 0, 0, 0, 0, 0x46 } };

const IGlobalInterfaceTable = extern struct {
    vtable: *const extern struct {
        QueryInterface: *const anyopaque,
        AddRef: *const anyopaque,
        Release: *const anyopaque,
        RegisterInterfaceInGlobal: *const fn (*IGlobalInterfaceTable, P, *const GUID, *u32) callconv(.winapi) HRESULT,
        RevokeInterfaceFromGlobal: *const fn (*IGlobalInterfaceTable, u32) callconv(.winapi) HRESULT,
        GetInterfaceFromGlobal: *const fn (*IGlobalInterfaceTable, u32, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
    },
};

/// The process's one GIT (it is free-threaded), made on the UI thread the
/// first time a page is registered and kept for the life of the process.
var git_table: ?*IGlobalInterfaceTable = null;

/// Register the page's provider (an `IRawElementProviderSimple`, UI thread)
/// and return its cookie, or null when the GIT cannot be had.
pub fn registerPage(provider: P) ?u32 {
    if (git_table == null) {
        var out: ?*anyopaque = null;
        const hr = w32.CoCreateInstance(&CLSID_StdGlobalInterfaceTable, null, w32.CLSCTX_INPROC_SERVER, &IID_IGlobalInterfaceTable, &out);
        if (com.failed(hr)) {
            log.warn("no global interface table hr=0x{X:0>8}; the page is not reachable by UI Automation", .{@as(u32, @bitCast(hr))});
            return null;
        }
        git_table = @ptrCast(@alignCast(out orelse return null));
    }
    const git = git_table.?;
    var cookie: u32 = 0;
    const hr = git.vtable.RegisterInterfaceInGlobal(git, provider, &IID_IRawElementProviderSimple, &cookie);
    if (com.failed(hr)) {
        log.warn("RegisterInterfaceInGlobal hr=0x{X:0>8}; the page is not reachable by UI Automation", .{@as(u32, @bitCast(hr))});
        return null;
    }
    return cookie;
}

fn pageFromCookie(cookie: u32) ?P {
    const git = git_table orelse return null;
    var out: ?*anyopaque = null;
    if (com.failed(git.vtable.GetInterfaceFromGlobal(git, cookie, &IID_IRawElementProviderSimple, &out))) return null;
    return out;
}

fn revokeCookie(cookie: u32) void {
    const git = git_table orelse return;
    _ = git.vtable.RevokeInterfaceFromGlobal(git, cookie);
}

// --------------------------------------------------------------- provider

const SimpleVtbl = extern struct {
    QueryInterface: *const fn (P, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
    AddRef: *const fn (P) callconv(.winapi) u32,
    Release: *const fn (P) callconv(.winapi) u32,
    get_ProviderOptions: *const fn (P, *i32) callconv(.winapi) HRESULT,
    GetPatternProvider: *const fn (P, i32, *?*anyopaque) callconv(.winapi) HRESULT,
    GetPropertyValue: *const fn (P, i32, *VARIANT) callconv(.winapi) HRESULT,
    get_HostRawElementProvider: *const fn (P, *?*anyopaque) callconv(.winapi) HRESULT,
};

const OverrideVtbl = extern struct {
    QueryInterface: *const fn (P, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
    AddRef: *const fn (P) callconv(.winapi) u32,
    Release: *const fn (P) callconv(.winapi) u32,
    GetOverrideProviderForHwnd: *const fn (P, w32.HWND, *?*anyopaque) callconv(.winapi) HRESULT,
};

/// Is `child` the page's input window under `host`? Its class and its parent.
fn isPageWindow(host: w32.HWND, child: w32.HWND) bool {
    if (w32.GetParent(child) != host) return false;
    var cls: [32]u16 = undefined;
    const n = w32.GetClassNameW(child, &cls, cls.len);
    if (n <= 0) return false;
    return isPageClass(cls[0..@intCast(n)]);
}

fn isPageClass(cls: []const u16) bool {
    return std.mem.eql(u16, cls, std.unicode.utf8ToUtf16LeStringLiteral(page_window_class));
}

pub const Host = struct {
    simple: *const SimpleVtbl = &simple_vtbl,
    over: *const OverrideVtbl = &override_vtbl,
    refs: i32 = 1,
    alloc: Allocator,
    hwnd: w32.HWND,
    /// The page's provider in the GIT; 0 once detached.
    cookie: u32,
    /// The pane's id, for the one log line the acceptance reads.
    pane_id: [36]u8,
    /// Set the first time an override was handed out (any thread).
    answered: bool = false,
    /// Seams for the unit test: which windows are the page's, and how a
    /// cookie becomes a provider.
    is_page: *const fn (w32.HWND, w32.HWND) bool = isPageWindow,
    fetch: *const fn (u32) ?P = pageFromCookie,

    pub fn create(alloc: Allocator, hwnd: w32.HWND, cookie: u32, pane_id: [36]u8) !*Host {
        const self = try alloc.create(Host);
        self.* = .{ .alloc = alloc, .hwnd = hwnd, .cookie = cookie, .pane_id = pane_id };
        return self;
    }

    /// The pane is going (UI thread): no more overrides, the provider leaves
    /// the GIT, and the pane's reference is dropped.
    pub fn detach(self: *Host) void {
        const cookie = @atomicRmw(u32, &self.cookie, .Xchg, 0, .acq_rel);
        if (cookie != 0) revokeCookie(cookie);
        _ = self.release();
    }

    /// `WM_GETOBJECT(UiaRootObjectId)`'s answer: this object as the root.
    pub fn simplePtr(self: *Host) *anyopaque {
        return @ptrCast(&self.simple);
    }

    fn addRef(self: *Host) u32 {
        const prev = @atomicRmw(i32, &self.refs, .Add, 1, .monotonic);
        return @intCast(prev + 1);
    }

    fn release(self: *Host) u32 {
        const prev = @atomicRmw(i32, &self.refs, .Sub, 1, .acq_rel);
        const now = prev - 1;
        if (now == 0) self.alloc.destroy(self);
        return @intCast(@max(now, 0));
    }

    fn queryInterface(self: *Host, riid: *const GUID, out: *?*anyopaque) HRESULT {
        out.* = if (com.guidEql(riid, &com.IID_IUnknown) or com.guidEql(riid, &IID_IRawElementProviderSimple))
            @ptrCast(&self.simple)
        else if (com.guidEql(riid, &IID_IRawElementProviderHwndOverride))
            @ptrCast(&self.over)
        else
            null;
        if (out.* == null) return E_NOINTERFACE;
        _ = self.addRef();
        return com.S_OK;
    }

    /// UIA's worker thread: the page's provider for its input window, owned
    /// by the caller, or null for any other window.
    fn overrideFor(self: *Host, child: w32.HWND) ?P {
        const cookie = @atomicLoad(u32, &self.cookie, .acquire);
        if (cookie == 0) return null;
        if (!self.is_page(self.hwnd, child)) return null;
        const p = self.fetch(cookie) orelse return null;
        if (!@atomicRmw(bool, &self.answered, .Xchg, true, .acq_rel))
            log.info("viewer pane {s}: UI Automation override answered with the page's provider for Chromium's window (T4080)", .{&self.pane_id});
        return p;
    }
};

fn fromSimple(p: P) *Host {
    const fp: *(*const SimpleVtbl) = @ptrCast(@alignCast(p));
    return @fieldParentPtr("simple", fp);
}

fn fromOverride(p: P) *Host {
    const fp: *(*const OverrideVtbl) = @ptrCast(@alignCast(p));
    return @fieldParentPtr("over", fp);
}

const simple_vtbl: SimpleVtbl = .{
    .QueryInterface = struct {
        fn f(p: P, riid: *const GUID, out: *?*anyopaque) callconv(.winapi) HRESULT {
            return fromSimple(p).queryInterface(riid, out);
        }
    }.f,
    .AddRef = struct {
        fn f(p: P) callconv(.winapi) u32 {
            return fromSimple(p).addRef();
        }
    }.f,
    .Release = struct {
        fn f(p: P) callconv(.winapi) u32 {
            return fromSimple(p).release();
        }
    }.f,
    .get_ProviderOptions = struct {
        fn f(_: P, out: *i32) callconv(.winapi) HRESULT {
            out.* = ServerSideProvider;
            return com.S_OK;
        }
    }.f,
    .GetPatternProvider = struct {
        fn f(_: P, _: i32, out: *?*anyopaque) callconv(.winapi) HRESULT {
            out.* = null;
            return com.S_OK;
        }
    }.f,
    .GetPropertyValue = struct {
        fn f(_: P, _: i32, out: *VARIANT) callconv(.winapi) HRESULT {
            // VT_EMPTY: every property comes from the HWND host provider.
            out.* = std.mem.zeroes(VARIANT);
            return com.S_OK;
        }
    }.f,
    .get_HostRawElementProvider = struct {
        fn f(p: P, out: *?*anyopaque) callconv(.winapi) HRESULT {
            return UiaHostProviderFromHwnd(fromSimple(p).hwnd, out);
        }
    }.f,
};

const override_vtbl: OverrideVtbl = .{
    .QueryInterface = struct {
        fn f(p: P, riid: *const GUID, out: *?*anyopaque) callconv(.winapi) HRESULT {
            return fromOverride(p).queryInterface(riid, out);
        }
    }.f,
    .AddRef = struct {
        fn f(p: P) callconv(.winapi) u32 {
            return fromOverride(p).addRef();
        }
    }.f,
    .Release = struct {
        fn f(p: P) callconv(.winapi) u32 {
            return fromOverride(p).release();
        }
    }.f,
    .GetOverrideProviderForHwnd = struct {
        fn f(p: P, child: w32.HWND, out: *?*anyopaque) callconv(.winapi) HRESULT {
            out.* = fromOverride(p).overrideFor(child);
            return com.S_OK;
        }
    }.f,
};

const testing = std.testing;

fn testIsPage(host: w32.HWND, child: w32.HWND) bool {
    return @intFromPtr(host) == 0x10 and @intFromPtr(child) == 0x42;
}

fn testFetch(cookie: u32) ?P {
    return if (cookie == 7) @ptrFromInt(0x1000) else null;
}

test "T4080: the host provider answers both interfaces and overrides only the page's window" {
    var id: [36]u8 = undefined;
    @memset(&id, 'x');
    const h = try Host.create(testing.allocator, @ptrFromInt(0x10), 7, id);
    h.is_page = testIsPage;
    h.fetch = testFetch;
    var out: ?*anyopaque = null;
    try testing.expectEqual(com.S_OK, h.simple.QueryInterface(h.simplePtr(), &IID_IRawElementProviderHwndOverride, &out));
    const ov = out.?;
    try testing.expectEqual(@as(i32, 2), h.refs);
    var got: ?*anyopaque = null;
    try testing.expectEqual(com.S_OK, h.over.GetOverrideProviderForHwnd(ov, @ptrFromInt(0x42), &got));
    try testing.expectEqual(@as(usize, 0x1000), @intFromPtr(got.?));
    try testing.expect(h.answered);
    // Another child window of the host (the nav bar) is not overridden.
    try testing.expectEqual(com.S_OK, h.over.GetOverrideProviderForHwnd(ov, @ptrFromInt(0x43), &got));
    try testing.expect(got == null);
    var opts: i32 = 0;
    _ = h.simple.get_ProviderOptions(h.simplePtr(), &opts);
    try testing.expectEqual(ServerSideProvider, opts);
    // IUnknown is the simple face, so identity holds across interfaces.
    try testing.expectEqual(com.S_OK, h.over.QueryInterface(ov, &com.IID_IUnknown, &out));
    try testing.expectEqual(@intFromPtr(h.simplePtr()), @intFromPtr(out.?));
    _ = h.simple.Release(h.simplePtr());
    try testing.expectEqual(E_NOINTERFACE, h.simple.QueryInterface(h.simplePtr(), &IID_IGlobalInterfaceTable, &out));
    // Detached (cookie gone): nothing is overridden any more, and a client's
    // reference keeps the object alive past the pane's.
    _ = h.addRef();
    h.cookie = 0;
    _ = h.release();
    try testing.expectEqual(com.S_OK, h.over.GetOverrideProviderForHwnd(ov, @ptrFromInt(0x42), &got));
    try testing.expect(got == null);
    _ = h.over.Release(ov);
    _ = h.release();
}

test "T4080: only Chromium's input window class is the page's" {
    try testing.expect(isPageClass(std.unicode.utf8ToUtf16LeStringLiteral("Chrome_WidgetWin_0")));
    try testing.expect(!isPageClass(std.unicode.utf8ToUtf16LeStringLiteral("GhozttyViewerNav")));
    try testing.expect(!isPageClass(std.unicode.utf8ToUtf16LeStringLiteral("Chrome_WidgetWin_1")));
}
