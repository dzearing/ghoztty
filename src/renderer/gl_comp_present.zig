//! Terminal pane presentation through a DXGI flip-model swap chain hosted in
//! a composition visual (T2466, T2360 step 2), instead of WGL `SwapBuffers`
//! into the pane's GDI-redirected window.
//!
//! The renderer keeps drawing with OpenGL into its offscreen target, exactly
//! as before. Only the last hop changes: the target is blitted into a D3D11
//! texture that `WGL_NV_DX_interop2` shares with GL, copied into the back
//! buffer of a composition swap chain, and `Present`ed. The swap chain is the
//! content of a DirectComposition visual on the pane's own window, so DWM
//! composes the pane from a flip-model surface rather than from the window's
//! redirection bitmap.
//!
//! Hosting is DirectComposition rather than Windows.UI.Composition's
//! `CreateCompositionSurfaceForSwapChain` for THIS step, and that is a
//! mechanism call recorded in T2466: everything here lives on the renderer
//! thread, which runs a libxev loop and pumps no messages. A WinRT Compositor
//! commits implicitly from its DispatcherQueue's pump, so on this thread its
//! visual tree would never be committed; a DComp device commits explicitly from
//! any thread. The swap chain - the part with real weight - is the same object
//! either way, so step 5 wraps it with `CreateCompositionSurfaceForSwapChain`
//! when the pane visual joins the window's composition tree.
//!
//! Why an intermediate texture instead of registering the back buffer with GL:
//! a flip-model swap chain rotates its buffers on every Present, and an interop
//! registration names one D3D resource for its lifetime. Copying into buffer 0
//! after the GL write is correct on every driver, at the cost of one GPU copy.
//!
//! On by default since T2514 (`GHOZTTY_COMP_PRESENT=0` opts out); any failure falls back
//! to the WGL path for the life of the pane and says why in the log. Every slot
//! below was checked against the 10.0.22621.0 SDK headers (d3d11.h, dxgi.h,
//! dxgi1_2.h, dcomp.h) and the WGL_NV_DX_interop2 spec.
const std = @import("std");
const builtin = @import("builtin");
const gl = @import("opengl");
const gl_loader = @import("gl_loader.zig");
const gl_robust = @import("gl_robust.zig");
const comp_overlay = @import("comp_overlay.zig");
const present_stamps = @import("present_stamps.zig");
const gl_comp_pool = @import("gl_comp_pool.zig");

const log = std.log.scoped(.comp_present);

const GUID = std.os.windows.GUID;
/// A Win32 HRESULT is a 32-bit LONG. `std.os.windows.HRESULT` is `c_long`,
/// which is 64 bits on Linux, so the hex `@bitCast`s below (and in the tests
/// the Linux none lane compiles, T3331) only hold with the width spelled out.
const HRESULT = i32;
const HWND = std.os.windows.HWND;
const HANDLE = ?*anyopaque;
const Obj = *anyopaque;

pub const Error = error{
    Disabled,
    Unavailable,
    NoInterop,
    ComFailed,
    InteropFailed,
    GLFailed,
};

/// The environment knob that opts a pane into this path. Read once per pane.
pub const env_knob = "GHOZTTY_COMP_PRESENT";

/// Whether the knob's value asks for the composition path. "1"/"true"/"on".
pub fn knobOn(value: ?[]const u8) bool {
    const v = std.mem.trim(u8, value orelse return false, " \t\r\n");
    return std.mem.eql(u8, v, "1") or
        std.ascii.eqlIgnoreCase(v, "true") or
        std.ascii.eqlIgnoreCase(v, "on");
}

/// Whether the knob's value turns the path OFF. "0"/"false"/"off".
pub fn knobOff(value: ?[]const u8) bool {
    const v = std.mem.trim(u8, value orelse return false, " \t\r\n");
    return std.mem.eql(u8, v, "0") or
        std.ascii.eqlIgnoreCase(v, "false") or
        std.ascii.eqlIgnoreCase(v, "off");
}

/// What a pane gets with no knob set (T2514): the composition present is the
/// default and the knob is an opt-out (`GHOZTTY_COMP_PRESENT=0`). It was held
/// at false until the harnesses that went red on the default path were
/// cleared (T2747-T2749). A machine that cannot build the path (no
/// WGL_NV_DX_interop2 - Mesa, WARP-only, Remote Desktop) logs `composition
/// present unavailable` and presents with SwapBuffers either way.
pub const default_on = true;

/// An explicit off wins, an explicit on wins, anything else is the default.
pub fn wantedWith(value: ?[]const u8, default: bool) bool {
    if (knobOff(value)) return false;
    if (knobOn(value)) return true;
    return default;
}

pub fn wanted(value: ?[]const u8) bool {
    return wantedWith(value, default_on);
}

pub fn enabled() bool {
    if (comptime builtin.os.tag != .windows) return false;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, env_knob) catch return wanted(null);
    defer std.heap.page_allocator.free(raw);
    return wanted(raw);
}

/// `GHOZTTY_COMP_RESIZE_BUFFERS=1` (T2598 A/B): resize the swap chain to the
/// frame's exact size on every size change, as before, instead of growing it
/// in buckets and presenting a source rectangle. Read once per pane.
fn exactBuffers() bool {
    if (comptime builtin.os.tag != .windows) return false;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_COMP_RESIZE_BUFFERS") catch return false;
    defer std.heap.page_allocator.free(raw);
    return knobOn(raw);
}

/// `GHOZTTY_COMP_SHARED_DEVICE=0` (T2968 A/B): every pane creates its own
/// D3D11 device again, as before. On by default - anything but an explicit
/// off shares one device across the process.
pub fn sharedDeviceWanted(value: ?[]const u8) bool {
    return !knobOff(value);
}

fn sharedDeviceEnabled() bool {
    if (comptime builtin.os.tag != .windows) return false;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_COMP_SHARED_DEVICE") catch return sharedDeviceWanted(null);
    defer std.heap.page_allocator.free(raw);
    return sharedDeviceWanted(raw);
}

/// Live GL interop opens on each pooled device, under `gl_comp_pool`'s cap
/// (T4506).
var pool_opens: [DeviceCache.pool_max]std.atomic.Value(u32) = .{std.atomic.Value(u32).init(0)} ** DeviceCache.pool_max;

/// Open the interop on `got`, taking one of its pool slots first when it is
/// pooled (T4506). Null when the device is full or the driver refused.
fn openPooled(interop: Interop, got: Device, cap: ?u32) HANDLE {
    if (!got.shared) return interop.open(got.device);
    if (!gl_comp_pool.tryReserve(&pool_opens[got.pool_index], cap)) return null;
    const h = interop.open(got.device);
    if (h == null) gl_comp_pool.release(&pool_opens[got.pool_index]);
    return h;
}

fn debugFailAfter() ?u64 {
    if (comptime builtin.mode != .Debug) return null;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_COMP_PRESENT_FAIL_AFTER") catch return null;
    defer std.heap.page_allocator.free(raw);
    return std.fmt.parseInt(u64, std.mem.trim(u8, raw, " \t\r\n"), 10) catch null;
}

/// `GHOZTTY_COMP_REPEAT_PRESENT=1` (debug builds only, T2977): an unchanged
/// frame is presented again through the chain even when it already shows it,
/// the pre-T2977 shape. The negative control of comp-repeat-present.ps1.
/// Read once per process: it is asked on every skipped frame.
pub fn debugRepeatPresent() bool {
    if (comptime builtin.mode != .Debug) return false;
    const S = struct {
        var once = std.once(read);
        var on: bool = false;
        fn read() void {
            const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_COMP_REPEAT_PRESENT") catch return;
            defer std.heap.page_allocator.free(raw);
            on = knobOn(raw);
        }
    };
    S.once.call();
    return S.on;
}

/// `GHOZTTY_COMP_PRESENT_SIMULATE_NO_INTEROP=1` (debug builds only, T2514):
/// every pane's chain fails to build at the interop stage, as on a GL with no
/// WGL_NV_DX_interop2.
fn debugNoInterop() bool {
    if (comptime builtin.mode != .Debug) return false;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_COMP_PRESENT_SIMULATE_NO_INTEROP") catch return false;
    defer std.heap.page_allocator.free(raw);
    return knobOn(raw);
}

/// `GHOZTTY_COMP_SIMULATE_NO_SOURCE_TRANSFORM=1` (debug builds only, T2775):
/// every source size is shown with the identity transform, the pre-T2625
/// shape, so a pane whose buffer outgrew its frame (a split shrink) is
/// stretched on screen. The negative control of comp-present-onscreen.ps1's
/// shrink checks.
fn debugNoSourceTransform() bool {
    if (comptime builtin.mode != .Debug) return false;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_COMP_SIMULATE_NO_SOURCE_TRANSFORM") catch return false;
    defer std.heap.page_allocator.free(raw);
    return knobOn(raw);
}

/// The blit rectangle that copies a GL target (origin bottom-left) into a
/// D3D texture (origin top-left) the right way up: the destination's Y runs
/// from `h` down to 0.
pub const Blit = struct { src: [4]i32, dst: [4]i32 };
pub fn flipBlit(w: u32, h: u32) Blit {
    const wi: i32 = @intCast(w);
    const hi: i32 = @intCast(h);
    return .{ .src = .{ 0, 0, wi, hi }, .dst = .{ 0, hi, wi, 0 } };
}

fn guid(comptime s: []const u8) GUID {
    return GUID.parse("{" ++ s ++ "}");
}

const IID_IDXGIDevice = guid("54ec77fa-1377-44e6-8c32-88fd5f44c84c");
const IID_IDXGIFactory2 = guid("50c83a1c-e072-4c48-87b0-3630fa36a6d0");
const IID_ID3D11Texture2D = guid("6f15aaf2-d208-4e89-9ab4-489535d34f9c");
const IID_IDCompositionDevice = guid("c37ea93a-e7aa-450d-b16f-9746cb0407f3");
const IID_IDXGIFactoryMedia = guid("41e7d1f2-a591-4f7b-a2e5-fa9c843e1c12");
const IID_IDXGISwapChain2 = guid("a8be2ac4-199f-4946-b331-79599fb98de7");
const COMPOSITIONOBJECT_ALL_ACCESS: u32 = 0x0003;

const DXGI_FORMAT_B8G8R8A8_UNORM: u32 = 87;
const DXGI_USAGE_RENDER_TARGET_OUTPUT: u32 = 0x20;
const DXGI_SCALING_STRETCH: u32 = 0;
const DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL: u32 = 3;
const DXGI_ALPHA_MODE_PREMULTIPLIED: u32 = 1;
const DXGI_ALPHA_MODE_IGNORE: u32 = 3;
const D3D_DRIVER_TYPE_HARDWARE: u32 = 1;
const D3D_DRIVER_TYPE_WARP: u32 = 5;
const D3D11_CREATE_DEVICE_BGRA_SUPPORT: u32 = 0x20;
const D3D11_SDK_VERSION: u32 = 7;
const D3D11_USAGE_DEFAULT: u32 = 0;
const D3D11_BIND_SHADER_RESOURCE: u32 = 0x8;
const D3D11_BIND_RENDER_TARGET: u32 = 0x20;
const WGL_ACCESS_WRITE_DISCARD_NV: u32 = 0x0002;
const GL_RENDERBUFFER: u32 = 0x8D41;

const DXGI_SWAP_CHAIN_DESC1 = extern struct {
    width: u32,
    height: u32,
    format: u32,
    stereo: i32,
    sample_count: u32,
    sample_quality: u32,
    buffer_usage: u32,
    buffer_count: u32,
    scaling: u32,
    swap_effect: u32,
    alpha_mode: u32,
    flags: u32,
};

const D3D11_BOX = extern struct {
    left: u32,
    top: u32,
    front: u32,
    right: u32,
    bottom: u32,
    back: u32,
};

/// The shared texture's size for a `need` x `need_h` frame (T2577): grown in
/// `share_bucket` steps and never shrunk, so a window-edge drag rebuilds it
/// (a new D3D texture, interop registration and GL framebuffer - most of a
/// resize step's first frame) once per bucket instead of on every step. The
/// frame is written to its top-left corner and only that is copied out.
pub const share_bucket: u32 = 256;
pub fn sharedCapacity(have_w: u32, have_h: u32, need_w: u32, need_h: u32) [2]u32 {
    if (have_w >= need_w and have_h >= need_h) return .{ have_w, have_h };
    const up = struct {
        fn f(have: u32, need: u32) u32 {
            if (have >= need) return have;
            return (std.math.divCeil(u32, need, share_bucket) catch unreachable) * share_bucket;
        }
    }.f;
    return .{ up(have_w, need_w), up(have_h, need_h) };
}

const D3D11_TEXTURE2D_DESC = extern struct {
    width: u32,
    height: u32,
    mip_levels: u32,
    array_size: u32,
    format: u32,
    sample_count: u32,
    sample_quality: u32,
    usage: u32,
    bind_flags: u32,
    cpu_access_flags: u32,
    misc_flags: u32,
};

// Vtable slots (IUnknown 0-2 everywhere).
const slot_dxgi_device_get_adapter = 7; // IDXGIObject 3-6, IDXGIDevice::GetAdapter
const slot_dxgi_object_get_parent = 6;
const slot_factory2_create_for_composition = 24;
const slot_factory_media_create_for_handle = 3; // IDXGIFactoryMedia
const slot_swapchain_present = 8;
const slot_swapchain_get_buffer = 9;
const slot_swapchain_resize_buffers = 13;
const slot_swapchain2_set_source_size = 29; // IDXGISwapChain 8-17, IDXGISwapChain1 18-28 (dxgi1_3.h)
// IDXGISwapChain2 after SetSourceSize: GetSourceSize 30, Set/GetMaximumFrameLatency
// 31/32, GetFrameLatencyWaitableObject 33, SetMatrixTransform 34 (dxgi1_3.h).
const slot_swapchain2_set_matrix_transform = 34;

/// DXGI_MATRIX_3X2_F: row-major 2x3 affine, `_11 _12 / _21 _22 / _31 _32`.
pub const Matrix3x2 = extern struct {
    m11: f32,
    m12: f32,
    m21: f32,
    m22: f32,
    m31: f32,
    m32: f32,
};

/// The transform that shows a `w` x `h` source rectangle of a `buf_w` x
/// `buf_h` composition swap chain at 1:1 (T2625). A composition chain
/// (DXGI_SCALING_STRETCH, the only scaling it allows) stretches its source
/// rectangle over the whole buffer size, so without this a split that shrank
/// a pane from 950 to 471 px showed its text at twice its width, and every
/// bucketed grow (T2598) was stretched by up to a bucket. Scaling by
/// source/buffer undoes exactly that stretch.
pub fn sourceTransform(w: u32, h: u32, buf_w: u32, buf_h: u32) Matrix3x2 {
    const sx: f32 = if (buf_w == 0) 1 else @as(f32, @floatFromInt(w)) / @as(f32, @floatFromInt(buf_w));
    const sy: f32 = if (buf_h == 0) 1 else @as(f32, @floatFromInt(h)) / @as(f32, @floatFromInt(buf_h));
    return .{ .m11 = sx, .m12 = 0, .m21 = 0, .m22 = sy, .m31 = 0, .m32 = 0 };
}
const slot_d3d11_device_create_texture2d = 5;
const slot_d3d11_context_copy_subresource_region = 46;
const slot_d3d11_context_copy_resource = 47;
const slot_dcomp_device_commit = 3;
const slot_dcomp_device_create_target = 6;
const slot_dcomp_device_create_visual = 7;
const slot_dcomp_target_set_root = 3;
const slot_dcomp_visual_set_content = 15;
// IDCompositionVisual::SetOffsetY(float): the overloads sit in reverse
// declaration order, animation 5 then float 6 (comp_overlay.zig, dcomp.h).
const slot_dcomp_visual_set_offset_y_float = 6;

fn slot(comptime F: type, obj: Obj, index: usize) F {
    const vtbl: *const [*]const *const anyopaque = @ptrCast(@alignCast(obj));
    return @ptrCast(vtbl.*[index]);
}

threadlocal var last_hr: HRESULT = 0;
/// The step in progress on this thread, so a failure names it in the log.
threadlocal var stage: []const u8 = "";

/// DCOMPOSITION_ERROR_SURFACE_BEING_RENDERED: a commit while another thread
/// holds a surface of the device between BeginDraw and EndDraw.
const DCOMPOSITION_ERROR_SURFACE_BEING_RENDERED: HRESULT = @bitCast(@as(u32, 0x88980801));

/// Whether a band commit that returned `hr` is retried on the next frame
/// rather than failing the presenter (T2559).
fn bandCommitRetries(hr: HRESULT) bool {
    return hr == DCOMPOSITION_ERROR_SURFACE_BEING_RENDERED;
}

test "a band commit refused mid-upload retries; any other failure fails (T2559)" {
    try std.testing.expect(bandCommitRetries(@bitCast(@as(u32, 0x88980801))));
    try std.testing.expect(!bandCommitRetries(0));
    try std.testing.expect(!bandCommitRetries(@bitCast(@as(u32, 0x80004005))));
    try std.testing.expect(!bandCommitRetries(@bitCast(@as(u32, 0x88980800))));
}

fn check(hr: HRESULT) Error!void {
    if (hr < 0) {
        last_hr = hr;
        return error.ComFailed;
    }
}

fn query(obj: Obj, iid: *const GUID) Error!Obj {
    const F = *const fn (Obj, *const GUID, *?Obj) callconv(.winapi) HRESULT;
    var out: ?Obj = null;
    try check(slot(F, obj, 0)(obj, iid, &out));
    return out orelse error.ComFailed;
}

fn release(obj: Obj) void {
    const F = *const fn (Obj) callconv(.winapi) u32;
    _ = slot(F, obj, 2)(obj);
}

fn addRef(obj: Obj) void {
    const F = *const fn (Obj) callconv(.winapi) u32;
    _ = slot(F, obj, 1)(obj);
}

/// ID3D11Device::GetDeviceRemovedReason (d3d11.h): S_OK while usable.
const slot_d3d11_device_get_removed_reason = 39;
/// IDXGISwapChain2::GetFrameLatencyWaitableObject (dxgi1_3.h).
const slot_swapchain2_get_waitable = 33;
const DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT: u32 = 0x40;
/// How long `begin` waits for the chain to take another frame before it
/// draws anyway. A vblank is at most ~33 ms; this only bounds a stuck chain.
const latency_wait_ms: u32 = 100;
const WAIT_OBJECT_0: u32 = 0;
extern "kernel32" fn WaitForSingleObject(HANDLE, u32) callconv(.winapi) u32;

/// A D3D11 device and its immediate context, each holding one reference
/// for the caller. `shared`: it is one of the process's pooled devices
/// (T2968), the one at `pool_index` (T3746).
pub const Device = struct {
    device: Obj,
    context: Obj,
    warp: bool,
    shared: bool,
    pool_index: u8 = 0,
};

/// Create a device: hardware first, WARP when there is none.
fn createDevice(create: D3D11CreateDeviceFn) Error!Device {
    var device: ?Obj = null;
    var context: ?Obj = null;
    var warp = false;
    if (create(null, D3D_DRIVER_TYPE_HARDWARE, null, D3D11_CREATE_DEVICE_BGRA_SUPPORT, null, 0, D3D11_SDK_VERSION, &device, null, &context) < 0) {
        warp = true;
        device = null;
        context = null;
        try check(create(null, D3D_DRIVER_TYPE_WARP, null, D3D11_CREATE_DEVICE_BGRA_SUPPORT, null, 0, D3D11_SDK_VERSION, &device, null, &context));
    }
    const dev = device orelse return error.ComFailed;
    const ctx = context orelse {
        release(dev);
        return error.ComFailed;
    };
    return .{ .device = dev, .context = ctx, .warp = warp, .shared = false };
}

/// Whether a cached device whose GetDeviceRemovedReason said `hr` can be
/// handed out again. Anything but S_OK is a removed or reset device, and
/// every pane built on it is already failing over (T2968).
pub fn cacheReusable(hr: HRESULT) bool {
    return hr == 0;
}

/// One D3D11 device for every pane in the process (T2968, audit PA-R02).
///
/// A device per pane cost about fifty driver threads, tens of MB of private
/// memory and its own GPU memory each: 10 panes took the app from 76 threads
/// to 611 (baseline-1). Every pane's swap chain, interop registration and
/// overlay upload now goes through this one device instead; each GL context
/// still opens it with its own `wglDXOpenDeviceNV`.
///
/// Many renderer threads and the window threads use its immediate context,
/// so it is shared only once ID3D10Multithread protection is on; a device
/// that cannot be protected goes to its one caller unshared, as before. A
/// removed device is never handed out again: the next `acquire` builds a
/// fresh one, and panes still holding the old one drop it as they fail over.
/// The cache keeps one reference for the life of the process.
///
/// T3746: it is a small POOL of such devices, not one. A driver caps how
/// many GL contexts may `wglDXOpenDeviceNV` one D3D11 device at once - the
/// NVIDIA driver on the dev box refuses the 16th, every time - so with one
/// device the 16th open pane lost the composition path (and, before T3739,
/// drew nothing on a reused window). A pane whose open is refused asks for
/// the next device (`acquireAt`), which is made on first use; slot 0 is what
/// every pane tries first, so a slot freed by a closed pane is filled again
/// before a new device is touched. Each pooled device is shared exactly as
/// slot 0 is, and lives for the process.
///
/// Since T3074 the window chrome (`chrome_comp.zig`) and the sidebar/child
/// hosts (`child_comp.zig`) take it too, and the chrome draws on it with
/// Direct2D from the GUI thread. Multithread protection makes each context
/// call atomic, not a sequence of them, so the rule that keeps that safe:
/// only the GUI thread binds pipeline state. Every other thread on this
/// device (renderers, overlay uploads) uses self-contained calls only -
/// copies, `UpdateSubresource`, `Present` - which bind nothing a draw in
/// flight relies on. A renderer-thread draw call would break that rule.
pub const DeviceCache = struct {
    /// How many devices the pool may hold (T3746). At `gl_comp_pool`'s 10
    /// opens per device (T4506) that is 120 composition panes; a pane past
    /// it presents with SwapBuffers, as on a machine with no interop.
    pub const pool_max = 12;

    const Entry = struct {
        device: ?Obj = null,
        context: ?Obj = null,
        warp: bool = false,
    };

    mutex: std.Thread.Mutex = .{},
    entries: [pool_max]Entry = .{Entry{}} ** pool_max,

    /// The first pooled device: what every pane tries first, and the one
    /// compositor hosts outside the renderer use (`processDevice`).
    pub fn acquire(self: *DeviceCache, create: D3D11CreateDeviceFn) Error!Device {
        return self.acquireAt(create, 0);
    }

    /// The pooled device at `index` (< `pool_max`), made on first use or
    /// remade when it was removed (T3746).
    pub fn acquireAt(self: *DeviceCache, create: D3D11CreateDeviceFn, index: u8) Error!Device {
        std.debug.assert(index < pool_max);
        self.mutex.lock();
        defer self.mutex.unlock();
        const e = &self.entries[index];
        if (e.device) |dev| {
            const reason = slot(*const fn (Obj) callconv(.winapi) HRESULT, dev, slot_d3d11_device_get_removed_reason)(dev);
            if (cacheReusable(reason)) {
                addRef(dev);
                addRef(e.context.?);
                return .{ .device = dev, .context = e.context.?, .warp = e.warp, .shared = true, .pool_index = index };
            }
            log.warn("shared D3D11 device {} was removed (hr=0x{x}); building a fresh one", .{ index, @as(u32, @bitCast(reason)) });
            dropEntry(e);
        }
        const fresh = try createDevice(create);
        const mt = query(fresh.device, &comp_overlay.IID_ID3D10Multithread) catch {
            log.warn("ID3D10Multithread unavailable; this pane keeps a device of its own", .{});
            return fresh;
        };
        _ = slot(*const fn (Obj, i32) callconv(.winapi) i32, mt, comp_overlay.slot_multithread_set_protected)(mt, 1);
        release(mt);
        e.device = fresh.device;
        e.context = fresh.context;
        e.warp = fresh.warp;
        addRef(fresh.device);
        addRef(fresh.context);
        if (index > 0) log.info("pooled D3D11 device {} created (the earlier ones refused another GL interop open)", .{index});
        return .{ .device = fresh.device, .context = fresh.context, .warp = fresh.warp, .shared = true, .pool_index = index };
    }

    /// Let go of the cache's own references (tests; the process cache is
    /// never dropped except for a removed device).
    pub fn deinit(self: *DeviceCache) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        for (&self.entries) |*e| dropEntry(e);
    }

    fn dropEntry(e: *Entry) void {
        if (e.context) |c| release(c);
        if (e.device) |d| release(d);
        e.* = .{};
    }
};

/// The pool slot a pane tries after the device at `index` refused its
/// interop open (T3746), or null when the pool is spent or the device is not
/// a pooled one (an unprotected device of its own has nowhere to go).
pub fn nextPoolIndex(got: Device) ?u8 {
    if (!got.shared) return null;
    if (got.pool_index + 1 >= DeviceCache.pool_max) return null;
    return got.pool_index + 1;
}

var device_cache: DeviceCache = .{};

/// The process's D3D11 device (T2968) for a compositor host outside the
/// renderer (T3040: the viewer contents card's slide), with one reference
/// each on the device and its context for the caller to release. The same
/// `GHOZTTY_COMP_SHARED_DEVICE=0` A/B as the panes: off, a device of its own.
/// Its immediate context is multithread-protected whenever `shared` is set.
pub fn processDevice() Error!Device {
    if (comptime builtin.os.tag != .windows) return error.Unavailable;
    const d3d11 = LoadLibraryW(std.unicode.utf8ToUtf16LeStringLiteral("d3d11.dll")) orelse
        return error.Unavailable;
    const d3d11_create: D3D11CreateDeviceFn = @ptrCast(GetProcAddress(d3d11, "D3D11CreateDevice") orelse
        return error.Unavailable);
    return if (sharedDeviceEnabled()) device_cache.acquire(d3d11_create) else createDevice(d3d11_create);
}

extern "kernel32" fn LoadLibraryW([*:0]const u16) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetProcAddress(*anyopaque, [*:0]const u8) callconv(.winapi) ?*anyopaque;

const D3D11CreateDeviceFn = *const fn (?Obj, u32, ?*anyopaque, u32, ?*const u32, u32, u32, *?Obj, ?*u32, *?Obj) callconv(.winapi) HRESULT;
const DCompCreateDeviceFn = *const fn (?Obj, *const GUID, *?Obj) callconv(.winapi) HRESULT;
const DCompCreateSurfaceHandleFn = *const fn (u32, ?*anyopaque, *HANDLE) callconv(.winapi) HRESULT;
extern "kernel32" fn CloseHandle(*anyopaque) callconv(.winapi) i32;

/// The swap chain's alpha mode (T2515). Opaque windows keep IGNORE, so DWM
/// never blends a pane it can treat as solid; a translucent one composes by
/// the frame's premultiplied alpha, as a per-pixel-alpha WGL pane does.
pub fn alphaMode(premultiplied: bool) u32 {
    return if (premultiplied) DXGI_ALPHA_MODE_PREMULTIPLIED else DXGI_ALPHA_MODE_IGNORE;
}

/// What a frame's alpha must be made before it is presented (T2515): on a
/// premultiplied chain whose window is opaque right now (toggled with
/// `toggle_background_opacity`), every pixel is forced to 1, which is the
/// picture an IGNORE chain - and the WGL path, whose window then stops
/// honouring alpha - shows. Otherwise the frame goes as drawn.
pub fn forceOpaqueAlpha(premultiplied: bool, window_translucent: bool) bool {
    return premultiplied and !window_translucent;
}

/// Whether a presenter must be rebuilt before this frame (T2515): an IGNORE
/// chain under a window that has turned translucent (a config reload took
/// `background-opacity` below 1) would keep the pane opaque, and a chain's
/// alpha mode is fixed when it is made.
pub fn needsAlphaRebuild(premultiplied: bool, window_translucent: bool) bool {
    return !premultiplied and window_translucent;
}

/// `D3D11_RESOURCE_MISC_SHARED`. The interop texture is created with it
/// (T2785): without it the GL driver opens the texture's allocation through
/// an internal alias, and about one close in seven of a pane that had been
/// resized left that window-sized allocation behind after a successful
/// `wglDXUnregisterObjectNV` (3 MB steps that never settled). With the flag
/// the driver opens the resource by its share handle, and the same 60-cycle
/// resize-and-close run stays flat.
const D3D11_RESOURCE_MISC_SHARED: u32 = 0x2;

/// The misc flags to try for the interop texture, in order: shared first,
/// then plain for a driver that refuses a shared render target.
pub fn sharedTextureMiscFlags(disabled: bool) []const u32 {
    const both = [_]u32{ D3D11_RESOURCE_MISC_SHARED, 0 };
    return if (disabled) both[1..] else both[0..];
}

/// `GHOZTTY_COMP_SHARED_TEXTURE=0` creates the interop texture plain (the
/// pre-T2785 shape), for an A/B on a driver where the shared one misbehaves.
fn sharedTextureDisabled() bool {
    if (comptime builtin.os.tag != .windows) return false;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_COMP_SHARED_TEXTURE") catch return false;
    defer std.heap.page_allocator.free(raw);
    return !wantedWith(raw, true);
}

/// What a pane gets with no `GHOZTTY_COMP_PANE_TREE` set (T4015): the pane
/// presents into its window's composition tree, and the knob is an opt-out
/// (`=0`), the shape T2514 gave the present path and T3954 the chrome. On
/// the child-window path DWM composes each divider-drag step's pane moves one
/// frame before the window's desk commit, so the grown terminal covered the
/// old bar for a frame on every step (T2400); in the tree both land in one
/// commit. A window with no chrome host (`GHOZTTY_COMP_CHROME=0`, or a host
/// that failed to build) still presents on its own child window.
pub const tree_default_on = true;

pub fn treeWanted(value: ?[]const u8) bool {
    return wantedWith(value, tree_default_on);
}

/// Whether panes should present into their window's tree (T2553,
/// `comp_tree.zig`) rather than a target on their own child window.
pub fn treeEnabled() bool {
    if (comptime builtin.os.tag != .windows) return false;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_COMP_PANE_TREE") catch return treeWanted(null);
    defer std.heap.page_allocator.free(raw);
    return treeWanted(raw);
}

/// Whether `GHOZTTY_COMP_PANE_TREE` is set to an explicit on (T2945): only
/// then is a window with no chrome host worth a warning, since with the
/// default nobody asked for the tree by name.
pub fn treeExplicitlyOn() bool {
    if (comptime builtin.os.tag != .windows) return false;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_COMP_PANE_TREE") catch return false;
    defer std.heap.page_allocator.free(raw);
    return knobOn(raw);
}

/// The WGL_NV_DX_interop2 entry points, resolved from the current context.
const Interop = struct {
    open: *const fn (?*anyopaque) callconv(.winapi) HANDLE,
    close: *const fn (HANDLE) callconv(.winapi) i32,
    register: *const fn (HANDLE, ?*anyopaque, u32, u32, u32) callconv(.winapi) HANDLE,
    unregister: *const fn (HANDLE, HANDLE) callconv(.winapi) i32,
    lock: *const fn (HANDLE, i32, [*]HANDLE) callconv(.winapi) i32,
    unlock: *const fn (HANDLE, i32, [*]HANDLE) callconv(.winapi) i32,

    const GetExtensionsStringFn = *const fn (?*anyopaque) callconv(.winapi) ?[*:0]const u8;

    fn resolve() Error!Interop {
        // T2514: debug builds can pretend the extension is missing, which is
        // what a Mesa, WARP-only or Remote Desktop GL looks like - the machines
        // the default flip must leave drawing through SwapBuffers.
        if (debugNoInterop()) return error.NoInterop;
        const api = gl_loader.active();
        const ext_proc = api.proc("wglGetExtensionsStringARB") orelse return error.NoInterop;
        const get_ext: GetExtensionsStringFn = @ptrCast(ext_proc);
        const exts = get_ext(api.getCurrentDC()) orelse return error.NoInterop;
        if (!gl_robust.hasExtension(std.mem.sliceTo(exts, 0), "WGL_NV_DX_interop2"))
            return error.NoInterop;
        return .{
            .open = @ptrCast(api.proc("wglDXOpenDeviceNV") orelse return error.NoInterop),
            .close = @ptrCast(api.proc("wglDXCloseDeviceNV") orelse return error.NoInterop),
            .register = @ptrCast(api.proc("wglDXRegisterObjectNV") orelse return error.NoInterop),
            .unregister = @ptrCast(api.proc("wglDXUnregisterObjectNV") orelse return error.NoInterop),
            .lock = @ptrCast(api.proc("wglDXLockObjectsNV") orelse return error.NoInterop),
            .unlock = @ptrCast(api.proc("wglDXUnlockObjectsNV") orelse return error.NoInterop),
        };
    }
};

/// One pane's presenter. Created, used and destroyed on the renderer thread,
/// with the pane's GL context current.
pub const Presenter = struct {
    device: Obj, // ID3D11Device
    context: Obj, // ID3D11DeviceContext
    swap: Obj, // IDXGISwapChain1
    /// The same swap chain as IDXGISwapChain2 (T2598): its buffers grow in
    /// `share_bucket` steps and each frame presents only its `width` x
    /// `height` corner (`SetSourceSize`), so a window-edge drag pays for
    /// `ResizeBuffers` once per bucket instead of on every step. Null when
    /// unavailable or `GHOZTTY_COMP_RESIZE_BUFFERS=1`: exact resizes, as before.
    swap2: ?Obj = null,
    /// The swap chain's buffer size, at least `width` x `height`.
    swap_w: u32 = 0,
    swap_h: u32 = 0,
    /// The pane's own device, target and visual on its child window. All
    /// null in tree mode, where the window thread hosts the visual instead.
    dcomp: ?Obj, // IDCompositionDevice
    target: ?Obj, // IDCompositionTarget
    visual: ?Obj, // IDCompositionVisual
    /// Tree mode (T2553): the composition surface handle the swap chain
    /// presents into, adopted by the window's tree. Closed in `releaseCom`,
    /// after the caller has retracted it from the slot.
    surface_handle: HANDLE = null,
    interop: Interop,
    interop_device: HANDLE,

    // Per-size state: the shared texture, its interop registration and the
    // GL framebuffer that writes into it.
    texture: ?Obj = null,
    registered: HANDLE = null,
    rbo: ?gl.Renderbuffer = null,
    fbo: ?gl.Framebuffer = null,
    width: u32 = 0,
    height: u32 = 0,
    /// The shared texture's own size, at least `width` x `height`
    /// (`sharedCapacity`).
    tex_w: u32 = 0,
    tex_h: u32 = 0,

    locked: bool = false,
    warp: bool = false,
    /// The flags the swap chain was created with; ResizeBuffers must pass
    /// the same ones.
    swap_flags: u32 = 0,
    /// The chain's frame-latency waitable object (T2968), when it has one.
    latency_wait: HANDLE = null,
    /// `begin` already took the chain's next-frame signal and no Present has
    /// spent it yet (a dropped frame), so the next `begin` must not wait.
    latency_token: bool = false,
    /// The device is the process-wide one (`DeviceCache`).
    shared_device: bool = false,
    /// Which pooled device (`shared_device` only), for `pool_opens`.
    pool_index: u8 = 0,
    /// The swap chain composes by alpha (`init`'s `premultiplied`, T2515).
    premultiplied: bool = false,
    /// The px the visual sits below its window's top: the banner band the
    /// window spans (T2566). Only the pane-local visual moves; in tree mode
    /// the window thread places the pane's visual.
    band: u32 = 0,

    /// Frames presented, for the debug-only failure seam below.
    presents: u64 = 0,
    /// The chain's last Present showed the caller's last whole target frame,
    /// so presenting that target again would put the same pixels back
    /// (T2977). A flip-model chain keeps its last frame on screen by itself.
    /// Owned by the caller (`OpenGL.drawFrameEnd`), which clears it for a
    /// frame that was written and then dropped. A new chain starts without
    /// one.
    shows_last_target: bool = false,
    /// The pane window this chain presents for, set by the caller after
    /// `init`: the key of its `present_stamps` clock (T2845).
    hwnd: ?HWND = null,
    /// `GHOZTTY_COMP_PRESENT_FAIL_AFTER=<n>`: debug builds fail the n+1th
    /// present, so the fallback to SwapBuffers can be watched happening
    /// (test\win32\comp-present.ps1). Never read in a release build.
    fail_after: ?u64 = null,

    /// Build the whole chain for `hwnd`. Needs the pane's GL context current.
    /// `tree`: present into a composition surface handle for the window's
    /// tree to adopt (`surface_handle`) instead of a target on `hwnd`.
    /// `premultiplied`: the window is translucent (T2515), so DWM composes
    /// the frame by its alpha - the renderer writes the background at
    /// `background-opacity`, premultiplied, the same pixels the WGL path
    /// hands a per-pixel-alpha window - instead of ignoring it.
    pub fn init(hwnd: HWND, width: u32, height: u32, tree: bool, premultiplied: bool) Error!Presenter {
        if (comptime builtin.os.tag != .windows) return error.Unavailable;

        stage = "wgl-interop";
        const interop = try Interop.resolve();

        stage = "load-libraries";
        const d3d11 = LoadLibraryW(std.unicode.utf8ToUtf16LeStringLiteral("d3d11.dll")) orelse
            return error.Unavailable;
        const dcomp_lib = LoadLibraryW(std.unicode.utf8ToUtf16LeStringLiteral("dcomp.dll")) orelse
            return error.Unavailable;
        const d3d11_create: D3D11CreateDeviceFn = @ptrCast(GetProcAddress(d3d11, "D3D11CreateDevice") orelse
            return error.Unavailable);
        const dcomp_create: DCompCreateDeviceFn = @ptrCast(GetProcAddress(dcomp_lib, "DCompositionCreateDevice") orelse
            return error.Unavailable);

        stage = "d3d11-device";
        var got = if (sharedDeviceEnabled())
            try device_cache.acquire(d3d11_create)
        else
            try createDevice(d3d11_create);

        // T3746: open the interop on the device before anything is built on
        // it. A pooled device whose driver refuses one more GL context (the
        // 16th on NVIDIA) sends this pane to the next device in the pool,
        // instead of out of the composition path.
        // T4506: a pooled device past `gl_comp_pool`'s cap is skipped without
        // asking the driver, whose refusals preceded a GPU hang and a crash.
        stage = "wgl-open-device";
        const cap = gl_comp_pool.opensCap();
        var opened: HANDLE = openPooled(interop, got, cap);
        while (opened == null) {
            const next = nextPoolIndex(got) orelse break;
            log.info("D3D11 device {} is full or refused a GL interop open; this pane tries pooled device {}", .{ got.pool_index, next });
            release(got.context);
            release(got.device);
            stage = "d3d11-device";
            got = try device_cache.acquireAt(d3d11_create, next);
            stage = "wgl-open-device";
            opened = openPooled(interop, got, cap);
        }
        const dev = got.device;
        errdefer release(dev);
        const ctx = got.context;
        errdefer release(ctx);
        const warp = got.warp;
        const interop_device = opened orelse return error.InteropFailed;
        errdefer _ = interop.close(interop_device);
        errdefer if (got.shared) gl_comp_pool.release(&pool_opens[got.pool_index]);

        stage = "dxgi-factory";
        const dxgi_device = try query(dev, &IID_IDXGIDevice);
        defer release(dxgi_device);
        var adapter: ?Obj = null;
        try check(slot(*const fn (Obj, *?Obj) callconv(.winapi) HRESULT, dxgi_device, slot_dxgi_device_get_adapter)(dxgi_device, &adapter));
        const adp = adapter orelse return error.ComFailed;
        defer release(adp);
        var factory: ?Obj = null;
        try check(slot(*const fn (Obj, *const GUID, *?Obj) callconv(.winapi) HRESULT, adp, slot_dxgi_object_get_parent)(adp, &IID_IDXGIFactory2, &factory));
        const fac = factory orelse return error.ComFailed;
        defer release(fac);

        stage = "swap-chain";
        // T2968: on the shared device a Present that blocks for the frame
        // queue would hold the device's lock and stall every other pane, so
        // the chain is waitable and `begin` does that wait before the frame,
        // outside the lock. A chain that refuses the flag is made without it.
        var desc: DXGI_SWAP_CHAIN_DESC1 = .{
            .width = @max(width, 1),
            .height = @max(height, 1),
            .format = DXGI_FORMAT_B8G8R8A8_UNORM,
            .stereo = 0,
            .sample_count = 1,
            .sample_quality = 0,
            .buffer_usage = DXGI_USAGE_RENDER_TARGET_OUTPUT,
            .buffer_count = 2,
            .scaling = DXGI_SCALING_STRETCH,
            .swap_effect = DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL,
            .alpha_mode = alphaMode(premultiplied),
            .flags = if (got.shared) DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT else 0,
        };
        var swap: ?Obj = null;
        var surface_handle: HANDLE = null;
        errdefer if (surface_handle) |h| {
            _ = CloseHandle(h);
        };
        if (tree) {
            stage = "surface-handle";
            const create_handle: DCompCreateSurfaceHandleFn = @ptrCast(GetProcAddress(dcomp_lib, "DCompositionCreateSurfaceHandle") orelse
                return error.Unavailable);
            try check(create_handle(COMPOSITIONOBJECT_ALL_ACCESS, null, &surface_handle));
            if (surface_handle == null) return error.ComFailed;
            stage = "swap-chain-for-handle";
            const media = try query(fac, &IID_IDXGIFactoryMedia);
            defer release(media);
            const create_for_handle = slot(*const fn (Obj, Obj, HANDLE, *const DXGI_SWAP_CHAIN_DESC1, ?Obj, *?Obj) callconv(.winapi) HRESULT, media, slot_factory_media_create_for_handle);
            var hr = create_for_handle(media, dev, surface_handle, &desc, null, &swap);
            if (hr < 0 and desc.flags != 0) {
                desc.flags = 0;
                swap = null;
                hr = create_for_handle(media, dev, surface_handle, &desc, null, &swap);
            }
            try check(hr);
        } else {
            const create_for_comp = slot(*const fn (Obj, Obj, *const DXGI_SWAP_CHAIN_DESC1, ?Obj, *?Obj) callconv(.winapi) HRESULT, fac, slot_factory2_create_for_composition);
            var hr = create_for_comp(fac, dev, &desc, null, &swap);
            if (hr < 0 and desc.flags != 0) {
                desc.flags = 0;
                swap = null;
                hr = create_for_comp(fac, dev, &desc, null, &swap);
            }
            try check(hr);
        }
        const sc = swap orelse return error.ComFailed;
        errdefer release(sc);
        const latency_wait: HANDLE = if (desc.flags != 0) waitableOf(sc) else null;
        errdefer if (latency_wait) |h| {
            _ = CloseHandle(h);
        };

        if (tree) {
            var self: Presenter = .{
                .device = dev,
                .context = ctx,
                .swap = sc,
                .dcomp = null,
                .target = null,
                .visual = null,
                .surface_handle = surface_handle,
                .interop = interop,
                .interop_device = interop_device,
                .width = desc.width,
                .height = desc.height,
                .swap_flags = desc.flags,
                .latency_wait = latency_wait,
                .shared_device = got.shared,
                .pool_index = got.pool_index,
                .warp = warp,
                .premultiplied = premultiplied,
                .fail_after = debugFailAfter(),
            };
            stage = "shared-texture";
            // The errdefers above still own the COM objects, the handle and
            // the interop device, so a failure here frees only what
            // `createShared` made.
            self.createShared(desc.width, desc.height) catch |err| {
                self.destroyShared();
                return err;
            };
            self.adoptSwap2();
            stage = "";
            return self;
        }

        stage = "dcomp-device";
        var dcomp: ?Obj = null;
        try check(dcomp_create(dxgi_device, &IID_IDCompositionDevice, &dcomp));
        const dc = dcomp orelse return error.ComFailed;
        errdefer release(dc);

        stage = "dcomp-target";
        var target: ?Obj = null;
        // topmost: the visual draws over the window's own (GDI) content.
        try check(slot(*const fn (Obj, HWND, i32, *?Obj) callconv(.winapi) HRESULT, dc, slot_dcomp_device_create_target)(dc, hwnd, 1, &target));
        const tg = target orelse return error.ComFailed;
        errdefer release(tg);

        stage = "dcomp-visual";
        var visual: ?Obj = null;
        try check(slot(*const fn (Obj, *?Obj) callconv(.winapi) HRESULT, dc, slot_dcomp_device_create_visual)(dc, &visual));
        const vis = visual orelse return error.ComFailed;
        errdefer release(vis);
        try check(slot(*const fn (Obj, ?Obj) callconv(.winapi) HRESULT, vis, slot_dcomp_visual_set_content)(vis, sc));
        try check(slot(*const fn (Obj, ?Obj) callconv(.winapi) HRESULT, tg, slot_dcomp_target_set_root)(tg, vis));
        try check(slot(*const fn (Obj) callconv(.winapi) HRESULT, dc, slot_dcomp_device_commit)(dc));

        var self: Presenter = .{
            .device = dev,
            .context = ctx,
            .swap = sc,
            .dcomp = dc,
            .target = tg,
            .visual = vis,
            .interop = interop,
            .interop_device = interop_device,
            .width = desc.width,
            .height = desc.height,
            .swap_flags = desc.flags,
            .latency_wait = latency_wait,
            .shared_device = got.shared,
            .pool_index = got.pool_index,
            .warp = warp,
            .premultiplied = premultiplied,
            .fail_after = debugFailAfter(),
        };
        // Only what `createShared` made: the errdefers above own the COM
        // objects and the interop device. `deinit` here released them a
        // second time, which on the shared device (T2968) would free the
        // cache's own reference out from under every other pane.
        errdefer self.destroyShared();

        stage = "shared-texture";
        try self.createShared(desc.width, desc.height);
        self.adoptSwap2();
        stage = "";
        return self;
    }

    /// The frame-latency waitable object of a chain made with
    /// DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT, or null.
    fn waitableOf(sc: Obj) HANDLE {
        const s2 = query(sc, &IID_IDXGISwapChain2) catch return null;
        defer release(s2);
        return slot(*const fn (Obj) callconv(.winapi) HANDLE, s2, slot_swapchain2_get_waitable)(s2);
    }

    /// Take the swap chain's IDXGISwapChain2 for source-size resizes (T2598).
    /// Its buffers are `width` x `height` as created.
    fn adoptSwap2(self: *Presenter) void {
        self.swap_w = self.width;
        self.swap_h = self.height;
        if (exactBuffers()) return;
        self.swap2 = query(self.swap, &IID_IDXGISwapChain2) catch null;
    }

    /// Resize the swap chain for a `w` x `h` frame. With `swap2` the buffers
    /// only grow, by whole buckets, and the frame is presented as a source
    /// rectangle; a source size the chain refuses drops to exact resizes for
    /// the life of the presenter.
    /// `trim` (T2974): the size has settled, so buffers grown for a larger
    /// size shrink back to a fresh allocation's buckets.
    fn resizeSwap(self: *Presenter, w: u32, h: u32, trim: bool) Error!void {
        // T2845: the window thread reads whether this was in flight.
        if (present_stamps.stampBegin(self.hwnd, .resize)) {
            defer present_stamps.stampEnd(self.hwnd, .resize);
            return self.resizeSwapInner(w, h, trim);
        }
        return self.resizeSwapInner(w, h, trim);
    }

    fn resizeSwapInner(self: *Presenter, w: u32, h: u32, trim: bool) Error!void {
        const resize =slot(*const fn (Obj, u32, u32, u32, u32, u32) callconv(.winapi) HRESULT, self.swap, slot_swapchain_resize_buffers);
        if (self.swap2) |s2| {
            const cap = if (trim) sharedCapacity(0, 0, w, h) else sharedCapacity(self.swap_w, self.swap_h, w, h);
            if (cap[0] != self.swap_w or cap[1] != self.swap_h) {
                stage = "resize-buffers";
                try check(resize(self.swap, 0, cap[0], cap[1], 0, self.swap_flags));
                self.swap_w = cap[0];
                self.swap_h = cap[1];
            }
            stage = "source-size";
            const set_source = slot(*const fn (Obj, u32, u32) callconv(.winapi) HRESULT, s2, slot_swapchain2_set_source_size);
            const set_matrix = slot(*const fn (Obj, *const Matrix3x2) callconv(.winapi) HRESULT, s2, slot_swapchain2_set_matrix_transform);
            if (set_source(s2, w, h) >= 0) {
                // Undo the chain's stretch of the source rectangle over the
                // buffer (T2625); applies from the next present.
                stage = "source-transform";
                const m = if (debugNoSourceTransform()) sourceTransform(1, 1, 1, 1) else sourceTransform(w, h, self.swap_w, self.swap_h);
                if (set_matrix(s2, &m) >= 0) return;
            }
            log.warn("swap chain refused source size {}x{} of {}x{}; resizing it exactly from here on", .{ w, h, self.swap_w, self.swap_h });
            // Back to the whole buffer at 1:1 before the exact resize below.
            const identity = sourceTransform(1, 1, 1, 1);
            _ = set_matrix(s2, &identity);
            release(s2);
            self.swap2 = null;
        }
        stage = "resize-buffers";
        try check(resize(self.swap, 0, w, h, 0, self.swap_flags));
        self.swap_w = w;
        self.swap_h = h;
    }

    /// The failing step and HRESULT of the last `init`/frame error on this
    /// thread, for the fallback log line.
    pub fn lastFailure() struct { stage: []const u8, hr: HRESULT } {
        return .{ .stage = stage, .hr = last_hr };
    }

    fn createShared(self: *Presenter, w: u32, h: u32) Error!void {
        const cap = sharedCapacity(0, 0, w, h);
        var desc: D3D11_TEXTURE2D_DESC = .{
            .width = cap[0],
            .height = cap[1],
            .mip_levels = 1,
            .array_size = 1,
            .format = DXGI_FORMAT_B8G8R8A8_UNORM,
            .sample_count = 1,
            .sample_quality = 0,
            .usage = D3D11_USAGE_DEFAULT,
            .bind_flags = D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE,
            .cpu_access_flags = 0,
            .misc_flags = 0,
        };
        const create = slot(*const fn (Obj, *const D3D11_TEXTURE2D_DESC, ?*const anyopaque, *?Obj) callconv(.winapi) HRESULT, self.device, slot_d3d11_device_create_texture2d);
        var tex: ?Obj = null;
        var hr: HRESULT = 0;
        for (sharedTextureMiscFlags(sharedTextureDisabled())) |misc| {
            desc.misc_flags = misc;
            tex = null;
            hr = create(self.device, &desc, null, &tex);
            if (hr >= 0 and tex != null) break;
            if (misc != 0) log.warn("shared interop texture refused (0x{x}); using a plain one", .{@as(u32, @bitCast(hr))});
        }
        try check(hr);
        const t = tex orelse return error.ComFailed;
        errdefer release(t);

        const rbo = gl.Renderbuffer.create() catch return error.GLFailed;
        errdefer rbo.destroy();
        const reg = self.interop.register(self.interop_device, t, rbo.id, GL_RENDERBUFFER, WGL_ACCESS_WRITE_DISCARD_NV) orelse
            return error.InteropFailed;
        errdefer _ = self.interop.unregister(self.interop_device, reg);

        const fbo = gl.Framebuffer.create() catch return error.GLFailed;
        errdefer fbo.destroy();
        {
            const fb = fbo.bind(.framebuffer) catch return error.GLFailed;
            defer fb.unbind();
            fb.renderbuffer(.color0, rbo) catch return error.GLFailed;
        }

        self.texture = t;
        self.registered = reg;
        self.rbo = rbo;
        self.fbo = fbo;
        self.width = w;
        self.height = h;
        self.tex_w = cap[0];
        self.tex_h = cap[1];
    }

    /// The pane is hidden and gave back its render targets (T2975): free the
    /// shared texture as well. `begin` sees `texture == null` and makes it
    /// again at the frame's size. GL context current, as for every call here.
    pub fn releaseShared(self: *Presenter) void {
        if (self.texture == null) return;
        self.destroyShared();
        self.tex_w = 0;
        self.tex_h = 0;
    }

    /// The pane is hidden and gave back its render targets (T3091): shrink
    /// the swap chain's buffers to a single pixel as well. Call after
    /// `releaseShared`, so `begin` sees `texture == null` and resizes the
    /// chain back to the frame's size on the first frame back. What a reveal
    /// shows until then is the frame DWM already holds: a flip-model chain's
    /// last Present stays on screen across ResizeBuffers until the next one,
    /// and the transform the next resize sets applies only from that Present.
    /// A refused resize leaves the chain as it was. GL context current.
    pub fn shrinkSwap(self: *Presenter) void {
        if (self.texture != null or self.locked) return;
        if (self.swap_w <= 1 and self.swap_h <= 1) return;
        const resize = slot(*const fn (Obj, u32, u32, u32, u32, u32) callconv(.winapi) HRESULT, self.swap, slot_swapchain_resize_buffers);
        const hr = resize(self.swap, 0, 1, 1, 0, self.swap_flags);
        if (hr < 0) {
            log.warn("hidden pane's swap chain refused a shrink (0x{x}); it keeps {}x{}", .{ @as(u32, @bitCast(hr)), self.swap_w, self.swap_h });
            return;
        }
        log.debug("hidden pane's swap chain shrunk from {}x{}", .{ self.swap_w, self.swap_h });
        self.swap_w = 1;
        self.swap_h = 1;
        self.shows_last_target = false;
    }

    fn destroyShared(self: *Presenter) void {
        if (self.locked) {
            var objs = [_]HANDLE{self.registered};
            _ = self.interop.unlock(self.interop_device, 1, &objs);
            self.locked = false;
        }
        if (self.fbo) |f| f.destroy();
        if (self.registered != null) _ = self.interop.unregister(self.interop_device, self.registered);
        if (self.rbo) |r| r.destroy();
        if (self.texture) |t| release(t);
        self.fbo = null;
        self.registered = null;
        self.rbo = null;
        self.texture = null;
    }

    /// The shared texture or the swap chain's buffers hold more than a fresh
    /// allocation for a `w` x `h` frame would (T2974): what a larger size
    /// left behind. Exact-resize chains (no `swap2`) never are.
    pub fn oversized(self: *const Presenter, w: u32, h: u32) bool {
        const fresh = sharedCapacity(0, 0, w, h);
        if (self.texture != null and (self.tex_w > fresh[0] or self.tex_h > fresh[1])) return true;
        return self.swap2 != null and (self.swap_w > fresh[0] or self.swap_h > fresh[1]);
    }

    /// Make the swap chain and the shared texture `w` x `h`, lock the shared
    /// texture for GL and return the GL framebuffer to blit the frame into.
    ///
    /// `trim` (T2974): the pane's size has held still (`storage_trim`), so a
    /// shared texture or swap chain still sized for a larger frame is rebuilt
    /// at this one's buckets. One rebuild frame per settle, never mid-drag.
    pub fn begin(self: *Presenter, w: u32, h: u32, trim: bool) Error!gl.Framebuffer {
        if (w == 0 or h == 0) return error.GLFailed;
        // T2968: wait for the chain to take another frame here, holding no
        // device lock, rather than inside a Present that holds the shared
        // device's. A timeout draws anyway; Present then waits as before.
        if (self.latency_wait) |h_wait| if (!self.latency_token) {
            self.latency_token = WaitForSingleObject(h_wait, latency_wait_ms) == WAIT_OBJECT_0;
        };
        const shrink = trim and self.oversized(w, h);
        if (w != self.width or h != self.height or self.texture == null or shrink) {
            try self.resizeSwap(w, h, shrink);
            const cap = if (shrink) sharedCapacity(0, 0, w, h) else sharedCapacity(self.tex_w, self.tex_h, w, h);
            if (self.texture == null or cap[0] != self.tex_w or cap[1] != self.tex_h) {
                self.destroyShared();
                stage = "shared-texture";
                try self.createShared(cap[0], cap[1]);
            }
            self.width = w;
            self.height = h;
        }
        if (!self.locked) {
            stage = "lock";
            var objs = [_]HANDLE{self.registered};
            if (self.interop.lock(self.interop_device, 1, &objs) == 0) return error.InteropFailed;
            self.locked = true;
        }
        return self.fbo.?;
    }

    /// Sit the pane's visual `band` px below its window's top (T2566), so the
    /// grid-sized swap chain shows under the banner band. The overlays hang
    /// under this visual and move with it (T2568 places them for it). A
    /// no-op when unchanged, and in tree mode, which has no visual here.
    pub fn setBand(self: *Presenter, band: u32) Error!void {
        if (band == self.band) return;
        const vis = self.visual orelse return;
        const dc = self.dcomp orelse return;
        stage = "band-offset";
        try check(slot(*const fn (Obj, f32) callconv(.winapi) HRESULT, vis, slot_dcomp_visual_set_offset_y_float)(vis, @floatFromInt(band)));
        const stamped = present_stamps.stampBegin(self.hwnd, .commit);
        defer if (stamped) present_stamps.stampEnd(self.hwnd, .commit);
        const hr =slot(*const fn (Obj) callconv(.winapi) HRESULT, dc, slot_dcomp_device_commit)(dc);
        stage = "";
        // The window thread uploads overlay pixels on this device (T2559's
        // banner, T2492's scrollbar), and a commit that lands between its
        // BeginDraw and EndDraw is refused. Not a failure: the band stays
        // unrecorded, so the next frame commits it again.
        if (bandCommitRetries(hr)) return;
        try check(hr);
        self.band = band;
    }

    /// Hand the frame GL wrote to D3D and present it. `present` false drops
    /// the frame (the layout outran it, T2418) but still releases the lock.
    pub fn end(self: *Presenter, present: bool) Error!void {
        if (!self.locked) return;
        stage = "unlock";
        var objs = [_]HANDLE{self.registered};
        self.locked = false;
        if (self.interop.unlock(self.interop_device, 1, &objs) == 0) return error.InteropFailed;
        if (!present) return;

        if (self.fail_after) |n| if (self.presents >= n) {
            stage = "simulated (debug test hook)";
            last_hr = 0;
            return error.ComFailed;
        };
        self.presents +%= 1;

        stage = "back-buffer";
        var back: ?Obj = null;
        try check(slot(*const fn (Obj, u32, *const GUID, *?Obj) callconv(.winapi) HRESULT, self.swap, slot_swapchain_get_buffer)(self.swap, 0, &IID_ID3D11Texture2D, &back));
        const bb = back orelse return error.ComFailed;
        defer release(bb);
        if (self.tex_w == self.width and self.tex_h == self.height and
            self.swap_w == self.width and self.swap_h == self.height)
        {
            slot(*const fn (Obj, Obj, Obj) callconv(.winapi) void, self.context, slot_d3d11_context_copy_resource)(self.context, bb, self.texture.?);
        } else {
            // The frame is the texture's top-left `width` x `height` (T2577),
            // and goes to the back buffer's, which is presented (T2598).
            const box: D3D11_BOX = .{ .left = 0, .top = 0, .front = 0, .right = self.width, .bottom = self.height, .back = 1 };
            slot(*const fn (Obj, Obj, u32, u32, u32, u32, Obj, u32, *const D3D11_BOX) callconv(.winapi) void, self.context, slot_d3d11_context_copy_subresource_region)(self.context, bb, 0, 0, 0, 0, self.texture.?, 0, &box);
        }

        stage = "present";
        // Sync interval 1: one frame per vblank, the same pacing SwapBuffers had.
        const stamped = present_stamps.stampBegin(self.hwnd, .present);
        defer if (stamped) present_stamps.stampEnd(self.hwnd, .present);
        self.latency_token = false;
        try check(slot(*const fn (Obj, u32, u32) callconv(.winapi) HRESULT, self.swap, slot_swapchain_present)(self.swap, 1, 0));
    }

    /// The tree the pane's window thread hangs its overlay visuals under
    /// (T2467, `comp_overlay.zig`). Null when the D3D11 context cannot be made
    /// multithread-protected: the window thread uploads overlay pixels through
    /// it while this thread copies frames, so an unprotected context is not
    /// shared and the overlays stay popups.
    pub fn overlayTree(self: *Presenter) ?comp_overlay.Shared {
        // Tree mode has no pane-local visual to hang overlays from; they stay
        // popups until they move onto the window's device too.
        const root = self.visual orelse return null;
        const dc = self.dcomp orelse return null;
        const mt = query(self.device, &comp_overlay.IID_ID3D10Multithread) catch {
            log.warn("ID3D10Multithread unavailable; overlays stay popups", .{});
            return null;
        };
        defer release(mt);
        _ = slot(*const fn (Obj, i32) callconv(.winapi) i32, mt, comp_overlay.slot_multithread_set_protected)(mt, 1);
        return .{ .dcomp = dc, .context = self.context, .root = root };
    }

    /// Tear everything down. Needs the GL context that `init` ran under to be
    /// current (the GL names and the interop device belong to it).
    pub fn deinit(self: *Presenter) void {
        self.destroyShared();
        if (self.interop_device != null) {
            _ = self.interop.close(self.interop_device);
            if (self.shared_device) gl_comp_pool.release(&pool_opens[self.pool_index]);
        }
        self.interop_device = null;
        self.releaseCom();
    }

    /// The GL context is gone (device lost): its names and the interop handles
    /// died with it, so they are dropped, never freed. Only the D3D/DComp side
    /// is released, which also removes the visual from the window.
    pub fn abandon(self: *Presenter) void {
        if (self.texture) |t| release(t);
        self.texture = null;
        self.fbo = null;
        self.rbo = null;
        self.registered = null;
        if (self.interop_device != null and self.shared_device) gl_comp_pool.release(&pool_opens[self.pool_index]);
        self.interop_device = null;
        self.locked = false;
        self.releaseCom();
    }

    fn releaseCom(self: *Presenter) void {
        // Detach the visual before the target goes, so the window falls back
        // to its own content in the same commit.
        if (self.target) |tg| {
            _ = slot(*const fn (Obj, ?Obj) callconv(.winapi) HRESULT, tg, slot_dcomp_target_set_root)(tg, null);
            if (self.dcomp) |dc| _ = slot(*const fn (Obj) callconv(.winapi) HRESULT, dc, slot_dcomp_device_commit)(dc);
        }
        if (self.visual) |v| release(v);
        if (self.target) |t| release(t);
        if (self.swap2) |s2| release(s2);
        self.swap2 = null;
        // T2772: DComp destroys the released visual and target only at the
        // next Commit; without it they hold the device (and the D3D11 device
        // under it) alive past the pane.
        if (self.dcomp) |d| {
            _ = slot(*const fn (Obj) callconv(.winapi) HRESULT, d, slot_dcomp_device_commit)(d);
            release(d);
        }
        release(self.swap);
        if (self.surface_handle) |h| _ = CloseHandle(h);
        self.surface_handle = null;
        if (self.latency_wait) |h| _ = CloseHandle(h);
        self.latency_wait = null;
        release(self.context);
        release(self.device);
    }
};

/// T3739: the composition path failed AND the pane's context could not move
/// onto its own window for SwapBuffers, so the pane draws nowhere visible.
/// Rather than stay blank for the life of the context it tries the
/// composition path again after `delay(attempt)` ms, a bounded number of
/// times. Null: no attempts left.
pub const stranded_retry_ms = [_]u32{ 250, 1000, 4000, 15000, 60000 };

pub fn strandedRetryDelay(attempt: usize) ?u32 {
    if (attempt >= stranded_retry_ms.len) return null;
    return stranded_retry_ms[attempt];
}

test "T3739: a stranded pane retries the composition path a bounded number of times, backing off" {
    var prev: u32 = 0;
    for (0..stranded_retry_ms.len) |i| {
        const d = strandedRetryDelay(i).?;
        try std.testing.expect(d > prev);
        prev = d;
    }
    try std.testing.expectEqual(@as(?u32, null), strandedRetryDelay(stranded_retry_ms.len));
    try std.testing.expectEqual(@as(?u32, null), strandedRetryDelay(100));
}

test "knobOn accepts 1/true/on and nothing else" {
    try std.testing.expect(knobOn("1"));
    try std.testing.expect(knobOn(" true\r\n"));
    try std.testing.expect(knobOn("ON"));
    try std.testing.expect(!knobOn(null));
    try std.testing.expect(!knobOn(""));
    try std.testing.expect(!knobOn("0"));
    try std.testing.expect(!knobOn("yes please"));
}

test "explicit knob values win and anything else is the default (T2514)" {
    for ([_]bool{ false, true }) |d| {
        try std.testing.expect(wantedWith("1", d));
        try std.testing.expect(wantedWith("on", d));
        try std.testing.expect(!wantedWith("0", d));
        try std.testing.expect(!wantedWith(" off\r\n", d));
        try std.testing.expect(!wantedWith("FALSE", d));
        // Unset or unrecognised: the default, never a silent flip either way.
        try std.testing.expectEqual(d, wantedWith(null, d));
        try std.testing.expectEqual(d, wantedWith("", d));
        try std.testing.expectEqual(d, wantedWith("yes please", d));
    }
    try std.testing.expectEqual(default_on, wanted(null));
}

test "T4015: panes present into the window's tree by default and =0 opts out" {
    try std.testing.expect(tree_default_on);
    try std.testing.expect(treeWanted(null));
    try std.testing.expect(treeWanted(""));
    try std.testing.expect(treeWanted("maybe"));
    try std.testing.expect(treeWanted("1"));
    try std.testing.expect(!treeWanted("0"));
    try std.testing.expect(!treeWanted(" Off\r\n"));
    try std.testing.expect(!treeWanted("false"));
}

test "the interop texture is tried shared first, plain as the fallback (T2785)" {
    try std.testing.expectEqualSlices(u32, &.{ D3D11_RESOURCE_MISC_SHARED, 0 }, sharedTextureMiscFlags(false));
    // The A/B knob drops the shared attempt entirely.
    try std.testing.expectEqualSlices(u32, &.{0}, sharedTextureMiscFlags(true));
}

test "flipBlit turns the GL target right way up in a D3D texture" {
    const b = flipBlit(640, 480);
    try std.testing.expectEqual([4]i32{ 0, 0, 640, 480 }, b.src);
    // Source row 0 (GL bottom) lands at destination y=480 side, i.e. the
    // D3D bottom; the destination rectangle runs top-down from h to 0.
    try std.testing.expectEqual([4]i32{ 0, 480, 640, 0 }, b.dst);
}

test "sharedCapacity grows by whole buckets and never shrinks" {
    // First frame: rounded up to the bucket in each direction.
    try std.testing.expectEqual([2]u32{ 512, 768 }, sharedCapacity(0, 0, 469, 723));
    // A shrinking drag keeps the texture it has.
    try std.testing.expectEqual([2]u32{ 512, 768 }, sharedCapacity(512, 768, 451, 723));
    // Exactly a bucket fits without growing.
    try std.testing.expectEqual([2]u32{ 512, 768 }, sharedCapacity(512, 768, 512, 768));
    // Growing past one side grows only that side.
    try std.testing.expectEqual([2]u32{ 768, 768 }, sharedCapacity(512, 768, 513, 700));
    try std.testing.expectEqual([2]u32{ 512, 1024 }, sharedCapacity(512, 768, 500, 769));
}

test "T2974: Presenter.oversized names storage a larger size left behind" {
    var dummy: u8 = 0;
    const obj: Obj = @ptrCast(&dummy);
    var p: Presenter = undefined;
    p.texture = null;
    p.swap2 = null;
    p.tex_w = 1536;
    p.tex_h = 1024;
    p.swap_w = 1536;
    p.swap_h = 1024;
    // No texture and exact-resize buffers: nothing to trim.
    try std.testing.expect(!p.oversized(451, 723));
    // A texture once 1400x860 at 451x723 now: two buckets too wide.
    p.texture = obj;
    try std.testing.expect(p.oversized(451, 723));
    // Within one bucket of the frame is the grow-only slack, not waste.
    p.tex_w = 512;
    p.tex_h = 768;
    try std.testing.expect(!p.oversized(451, 723));
    // The bucketed swap chain still holds the old size.
    p.swap2 = obj;
    try std.testing.expect(p.oversized(451, 723));
    p.swap_w = 512;
    p.swap_h = 768;
    try std.testing.expect(!p.oversized(451, 723));
}

test "T2625: a source rectangle is shown 1:1, not stretched over the buffer" {
    // The split that showed text at twice its width: 471 px of a 950 px chain.
    const m = sourceTransform(471, 646, 950, 646);
    try std.testing.expectApproxEqAbs(@as(f32, 471.0 / 950.0), m.m11, 1e-6);
    try std.testing.expectEqual(@as(f32, 1), m.m22);
    // A transform that maps the stretched buffer back onto the source size.
    try std.testing.expectApproxEqAbs(@as(f32, 471), m.m11 * 950, 1e-3);
    try std.testing.expectEqual(@as(f32, 0), m.m12);
    try std.testing.expectEqual(@as(f32, 0), m.m21);
    try std.testing.expectEqual(@as(f32, 0), m.m31);
    try std.testing.expectEqual(@as(f32, 0), m.m32);
    // A bucketed grow (T2598) is unstretched too; a full buffer is identity.
    try std.testing.expectApproxEqAbs(@as(f32, 1000.0 / 1024.0), sourceTransform(1000, 700, 1024, 768).m11, 1e-6);
    const id = sourceTransform(512, 768, 512, 768);
    try std.testing.expectEqual(@as(f32, 1), id.m11);
    try std.testing.expectEqual(@as(f32, 1), id.m22);
    try std.testing.expectEqual(@as(usize, 24), @sizeOf(Matrix3x2));
}

test "copy box desc matches the SDK layout" {
    try std.testing.expectEqual(@as(usize, 24), @sizeOf(D3D11_BOX));
}

test "swap chain desc matches the SDK layout" {
    try std.testing.expectEqual(@as(usize, 48), @sizeOf(DXGI_SWAP_CHAIN_DESC1));
    try std.testing.expectEqual(@as(usize, 44), @sizeOf(D3D11_TEXTURE2D_DESC));
}

test "T2515: a translucent window's chain composes by alpha, an opaque one ignores it" {
    try std.testing.expectEqual(DXGI_ALPHA_MODE_PREMULTIPLIED, alphaMode(true));
    try std.testing.expectEqual(DXGI_ALPHA_MODE_IGNORE, alphaMode(false));
}

test "T2515: alpha is forced opaque only on a premultiplied chain under an opaque window" {
    try std.testing.expect(forceOpaqueAlpha(true, false));
    try std.testing.expect(!forceOpaqueAlpha(true, true));
    try std.testing.expect(!forceOpaqueAlpha(false, false));
    try std.testing.expect(!forceOpaqueAlpha(false, true));
}

test "T2515: an opaque chain is rebuilt only once its window turns translucent" {
    try std.testing.expect(needsAlphaRebuild(false, true));
    try std.testing.expect(!needsAlphaRebuild(false, false));
    try std.testing.expect(!needsAlphaRebuild(true, true));
    try std.testing.expect(!needsAlphaRebuild(true, false));
}

test "T2968: the shared device knob is on unless explicitly off" {
    try std.testing.expect(sharedDeviceWanted(null));
    try std.testing.expect(sharedDeviceWanted("1"));
    try std.testing.expect(sharedDeviceWanted("anything"));
    try std.testing.expect(!sharedDeviceWanted("0"));
    try std.testing.expect(!sharedDeviceWanted("off"));
}

test "T2968: only a device that reports S_OK is handed out again" {
    try std.testing.expect(cacheReusable(0));
    try std.testing.expect(!cacheReusable(@bitCast(@as(u32, 0x887A0005)))); // DEVICE_REMOVED
    try std.testing.expect(!cacheReusable(@bitCast(@as(u32, 0x887A0007)))); // DEVICE_RESET
}

/// A fake COM object for the `DeviceCache` tests: one vtable that answers
/// QueryInterface (itself, or E_NOINTERFACE), AddRef/Release (counted),
/// slot 5 (SetMultithreadProtected) and slot 39 (GetDeviceRemovedReason).
const FakeCom = struct {
    vtbl: *const [40]*const anyopaque,
    refs: u32 = 1,
    removed: HRESULT = 0,
    protected: bool = false,
    no_multithread: bool = false,

    fn of(o: Obj) *FakeCom {
        return @ptrCast(@alignCast(o));
    }
    fn qi(o: Obj, _: *const GUID, out: *?Obj) callconv(.winapi) HRESULT {
        const f = of(o);
        if (f.no_multithread) {
            out.* = null;
            return @bitCast(@as(u32, 0x80004002));
        }
        f.refs += 1;
        out.* = o;
        return 0;
    }
    fn add(o: Obj) callconv(.winapi) u32 {
        of(o).refs += 1;
        return of(o).refs;
    }
    fn rel(o: Obj) callconv(.winapi) u32 {
        of(o).refs -= 1;
        return of(o).refs;
    }
    fn protect(o: Obj, on: i32) callconv(.winapi) i32 {
        of(o).protected = on != 0;
        return 0;
    }
    fn reason(o: Obj) callconv(.winapi) HRESULT {
        return of(o).removed;
    }
    fn unused() callconv(.winapi) void {}

    const vtable: [40]*const anyopaque = blk: {
        var v: [40]*const anyopaque = .{@as(*const anyopaque, @ptrCast(&unused))} ** 40;
        v[0] = @ptrCast(&qi);
        v[1] = @ptrCast(&add);
        v[2] = @ptrCast(&rel);
        v[5] = @ptrCast(&protect);
        v[39] = @ptrCast(&reason);
        break :blk v;
    };
};

const FakeFactory = struct {
    var pool: [8]FakeCom = undefined;
    var used: usize = 0;
    var creates: usize = 0;
    var fail_hardware = false;
    var no_multithread = false;
    var last_driver: u32 = 0;

    fn reset() void {
        used = 0;
        creates = 0;
        fail_hardware = false;
        no_multithread = false;
    }
    fn make() Obj {
        pool[used] = .{ .vtbl = &FakeCom.vtable, .no_multithread = no_multithread };
        used += 1;
        return @ptrCast(&pool[used - 1]);
    }
    fn create(_: ?Obj, driver: u32, _: ?*anyopaque, _: u32, _: ?*const u32, _: u32, _: u32, dev: *?Obj, _: ?*u32, ctx: *?Obj) callconv(.winapi) HRESULT {
        last_driver = driver;
        if (fail_hardware and driver == D3D_DRIVER_TYPE_HARDWARE) return @bitCast(@as(u32, 0x887A0004));
        creates += 1;
        dev.* = make();
        ctx.* = make();
        return 0;
    }
};

test "T2968: every pane gets the one protected device, each holding its own reference" {
    FakeFactory.reset();
    var cache: DeviceCache = .{};
    const a = try cache.acquire(FakeFactory.create);
    const b = try cache.acquire(FakeFactory.create);
    try std.testing.expectEqual(@as(usize, 1), FakeFactory.creates);
    try std.testing.expect(a.shared and b.shared);
    try std.testing.expectEqual(a.device, b.device);
    try std.testing.expectEqual(a.context, b.context);
    const dev = FakeCom.of(a.device);
    try std.testing.expect(dev.protected);
    // The cache's one + one per pane.
    try std.testing.expectEqual(@as(u32, 3), dev.refs);
    try std.testing.expectEqual(@as(u32, 3), FakeCom.of(a.context).refs);
    release(a.device);
    release(a.context);
    release(b.device);
    release(b.context);
    try std.testing.expectEqual(@as(u32, 1), dev.refs);
    cache.deinit();
    try std.testing.expectEqual(@as(u32, 0), dev.refs);
}

test "T2968: a removed device is never handed out again" {
    FakeFactory.reset();
    var cache: DeviceCache = .{};
    const a = try cache.acquire(FakeFactory.create);
    const old = FakeCom.of(a.device);
    old.removed = @bitCast(@as(u32, 0x887A0005));
    const b = try cache.acquire(FakeFactory.create);
    try std.testing.expectEqual(@as(usize, 2), FakeFactory.creates);
    try std.testing.expect(a.device != b.device);
    // The cache let go of the removed one; only the pane still holds it.
    try std.testing.expectEqual(@as(u32, 1), old.refs);
    release(a.device);
    release(a.context);
    release(b.device);
    release(b.context);
    cache.deinit();
    try std.testing.expectEqual(@as(u32, 0), FakeCom.of(b.device).refs);
}

test "T2968: a device that cannot be protected stays its one pane's" {
    FakeFactory.reset();
    FakeFactory.no_multithread = true;
    var cache: DeviceCache = .{};
    const a = try cache.acquire(FakeFactory.create);
    const b = try cache.acquire(FakeFactory.create);
    try std.testing.expect(!a.shared and !b.shared);
    try std.testing.expectEqual(@as(usize, 2), FakeFactory.creates);
    try std.testing.expectEqual(@as(u32, 1), FakeCom.of(a.device).refs);
    release(a.device);
    release(a.context);
    release(b.device);
    release(b.context);
    cache.deinit();
}

test "T3746: a pane refused by a pooled device gets the next one, and slot 0 stays first" {
    FakeFactory.reset();
    var cache: DeviceCache = .{};
    const a = try cache.acquire(FakeFactory.create);
    try std.testing.expectEqual(@as(u8, 0), a.pool_index);
    // Slot 0 refused the pane's interop open: it moves to slot 1, a new device.
    const next = nextPoolIndex(a).?;
    try std.testing.expectEqual(@as(u8, 1), next);
    const b = try cache.acquireAt(FakeFactory.create, next);
    try std.testing.expectEqual(@as(usize, 2), FakeFactory.creates);
    try std.testing.expect(b.shared and b.device != a.device);
    try std.testing.expectEqual(@as(u8, 1), b.pool_index);
    try std.testing.expect(FakeCom.of(b.device).protected);
    // Both stay pooled: the next pane still starts at slot 0, and slot 1 is
    // handed out again rather than rebuilt.
    const c = try cache.acquire(FakeFactory.create);
    const d = try cache.acquireAt(FakeFactory.create, 1);
    try std.testing.expectEqual(a.device, c.device);
    try std.testing.expectEqual(b.device, d.device);
    try std.testing.expectEqual(@as(usize, 2), FakeFactory.creates);
    for ([_]Device{ a, b, c, d }) |x| {
        release(x.device);
        release(x.context);
    }
    // The cache holds one reference on each pooled device; deinit drops all.
    try std.testing.expectEqual(@as(u32, 1), FakeCom.of(a.device).refs);
    try std.testing.expectEqual(@as(u32, 1), FakeCom.of(b.device).refs);
    cache.deinit();
    try std.testing.expectEqual(@as(u32, 0), FakeCom.of(a.device).refs);
    try std.testing.expectEqual(@as(u32, 0), FakeCom.of(b.device).refs);
}

test "T3746: the pool is bounded, and a device of its own has nowhere to go" {
    const last: Device = .{ .device = undefined, .context = undefined, .warp = false, .shared = true, .pool_index = DeviceCache.pool_max - 1 };
    try std.testing.expectEqual(@as(?u8, null), nextPoolIndex(last));
    const own: Device = .{ .device = undefined, .context = undefined, .warp = false, .shared = false };
    try std.testing.expectEqual(@as(?u8, null), nextPoolIndex(own));
    const first: Device = .{ .device = undefined, .context = undefined, .warp = false, .shared = true };
    try std.testing.expectEqual(@as(?u8, 1), nextPoolIndex(first));
}

test "T2968: no hardware adapter falls back to one shared WARP device" {
    FakeFactory.reset();
    FakeFactory.fail_hardware = true;
    var cache: DeviceCache = .{};
    const a = try cache.acquire(FakeFactory.create);
    try std.testing.expect(a.warp and a.shared);
    try std.testing.expectEqual(D3D_DRIVER_TYPE_WARP, FakeFactory.last_driver);
    release(a.device);
    release(a.context);
    cache.deinit();
}
