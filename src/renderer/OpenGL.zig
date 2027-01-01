//! Graphics API wrapper for OpenGL.
pub const OpenGL = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const builtin = @import("builtin");
const gl = @import("opengl");
const shadertoy = @import("shadertoy.zig");
const apprt = @import("../apprt.zig");
const font = @import("../font/main.zig");
const configpkg = @import("../config.zig");
const rendererpkg = @import("../renderer.zig");
const gl_report = @import("gl_report.zig");
const low_power = @import("low_power.zig");
const storage_trim = @import("storage_trim.zig");
const gl_loader = @import("gl_loader.zig");
const gl_robust = @import("gl_robust.zig");
const gl_trace = @import("gl_trace.zig");
const gl_comp_present = @import("gl_comp_present.zig");
const comp_overlay = @import("comp_overlay.zig");
const build_config = @import("../build_config.zig");
const resize_paint = @import("../apprt/win32/resize_paint.zig");
const Renderer = rendererpkg.GenericRenderer(OpenGL);

pub const GraphicsAPI = OpenGL;
pub const Target = @import("opengl/Target.zig");
pub const Frame = @import("opengl/Frame.zig");
pub const RenderPass = @import("opengl/RenderPass.zig");
pub const Pipeline = @import("opengl/Pipeline.zig");
const bufferpkg = @import("opengl/buffer.zig");
pub const Buffer = bufferpkg.Buffer;
pub const Sampler = @import("opengl/Sampler.zig");
pub const Texture = @import("opengl/Texture.zig");
pub const shaders = @import("opengl/shaders.zig");

pub const custom_shader_target: shadertoy.Target = .glsl;
// The fragCoord for OpenGL shaders is +Y = up.
pub const custom_shader_y_is_down = false;

/// Because OpenGL's frame completion is always
/// sync, we have no need for multi-buffering.
pub const swap_chain_count = 1;

const log = std.log.scoped(.opengl);

/// Win32 window declarations used alongside the GL context. The GL and WGL
/// entry points themselves are NOT here any more: they are resolved at run time
/// out of whichever implementation `gl_loader` chose, so that a machine whose
/// display driver cannot meet the version floor has a second one to try
/// (T1251). Binding them statically would also mean an `opengl32.dll` sitting
/// beside the exe was loaded for every launch, which is the hijack that made
/// the fallback unsafe to ship.
const wgl = if (apprt.runtime == apprt.win32) struct {
    extern "user32" fn WindowFromDC(hdc: ?*anyopaque) callconv(.c) ?std.os.windows.HWND;
    const RECT = extern struct { left: i32, top: i32, right: i32, bottom: i32 };
    extern "user32" fn GetClientRect(
        hwnd: std.os.windows.HWND,
        rect: *RECT,
    ) callconv(.c) i32;
    extern "kernel32" fn WaitForSingleObject(h: std.os.windows.HANDLE, ms: u32) callconv(.c) u32;
} else struct {};

/// We require at least OpenGL 4.3. Defined in `gl_report` rather than here so
/// the startup dialog can format the SAME numbers into the sentence it shows a
/// user whose display cannot meet them (T1224) - a floor that lives in two
/// places is a floor that eventually disagrees with the message about it.
pub const MIN_VERSION_MAJOR = gl_report.min_version_major;
pub const MIN_VERSION_MINOR = gl_report.min_version_minor;

alloc: std.mem.Allocator,

/// Alpha blending mode
blending: configpkg.Config.AlphaBlending,

/// The surface this renderer draws, kept only so the once-a-second frame
/// telemetry can name its pane (T1147). Deliberately NOT threadlocal state:
/// the first cut of this hung the pane id off `threadEnter`'s thread and
/// every sample logged `pane=-`, because the thread that enters the context
/// is not reliably the thread `drawFrameEnd` runs on. `drawFrameEnd` has
/// `self`, so `self` is where the answer belongs.
rt_surface: *apprt.Surface,

/// The most recently presented target, in case we need to present it again.
last_target: ?Target = null,

/// The client size the frame in progress is being drawn for, packed by
/// `resize_paint.packSize` (T2418): measured by `surfaceSize` at the start of
/// the frame and held against the window again in `drawFrameEnd`, which drops
/// the swap when the layout resized the pane in between. Win32 only; renderer
/// thread only.
drawn_client: u64 = 0,

/// The client size the previous frame was drawn for (T2485 D22), so a frame
/// can tell it is the first at a new size. Win32 only; renderer thread only.
resize_prev_client: u64 = 0,

/// Set by `surfaceSize` on the first frame at a new client size, read by
/// `drawFrameEnd` (T2485 D22 `GHOZTTY_RESIZE_FIX=twice`).
resize_first_frame: bool = false,

/// A frame's swap was dropped because the back buffer had not taken the
/// whole blit (T2485 D22 `verify`), so the next frame checks again even if
/// its size did not change. Renderer thread only.
resize_verify_pending: bool = false,

/// The 2x1 plain-RGBA framebuffer the D22 corner check copies into
/// (`probeFbo`). Owned by the GL context, like `snap_fbo`.
probe_fbo: ?gl.Framebuffer = null,
probe_rbo: ?gl.Renderbuffer = null,

/// The frame lab's planted magenta frame (T2383, `apprt/win32/lab_plant.zig`):
/// set by the renderer for one frame, consumed by the next `present`, which
/// clears the window to magenta instead of blitting the target. Renderer
/// thread only, like the rest of this struct.
lab_erase_next: bool = false,

/// Lazily-created FBO + renderbuffer used to downscale the last target
/// for hero-mode thumbnails (T59a, win32 only). Sized snap_w x snap_h.
/// Owned by the GL context (freed with it; renderer-thread only).
snap_fbo: ?gl.Framebuffer = null,
snap_rbo: ?gl.Renderbuffer = null,
snap_w: u32 = 0,
snap_h: u32 = 0,

/// The thumbnail readback in flight (T2930): the downscaled pixels are
/// being copied into `snap_pbo` by the GPU, and `fence` signals when they
/// are there. `captureThumbStart` fills it, `captureThumbFinish` empties it.
/// Renderer thread only; dropped (never deleted) with a lost context.
snap_pbo: gl.c.GLuint = 0,
snap_pbo_len: usize = 0,
snap_pending: ?ThumbPending = null,

/// Lost-device state (T1690, win32 only). Renderer-thread only, like every
/// other GL-touching field here.
device: DeviceState = .{},

/// The composition swap chain this pane presents through instead of
/// `SwapBuffers` (T2466, `gl_comp_present.zig`), when `GHOZTTY_COMP_PRESENT`
/// opted it in and the chain could be built. Null means the WGL path. Heap
/// allocated so the `*const` `threadExit` can still tear it down.
comp: ?*gl_comp_present.Presenter = null,
/// This pass's `present` wrote a whole target into the composition chain's
/// texture (not the lab's planted magenta), so once presented the chain shows
/// `last_target` (T2977, `Presenter.shows_last_target`).
comp_wrote_target: bool = false,

/// Whether this context has decided between the two paths yet. A failure
/// leaves it set with `comp` null: the pane stays on WGL until its context is
/// rebuilt.
comp_tried: bool = false,

/// T3739: when the composition path failed and the context could not move
/// onto the pane's window either, the frame (ms timestamp) at or after which
/// the composition path is tried again; 0 when none is scheduled. Bounded by
/// `gl_comp_present.strandedRetryDelay` over `comp_retries`.
comp_retry_at_ms: i64 = 0,
comp_retries: usize = 0,

/// The window presenter path (T2610 step 3c, T2615): when the surface has a
/// `present_link`, `present` blits the target into one of the link's two
/// slot textures through this FBO, and `drawFrameEnd` fences and publishes
/// it instead of swapping. Renderer thread only.
pres_fbo: ?gl.Framebuffer = null,
/// Each slot texture's storage, grown in `Target.grow_bucket` steps like the
/// target's, so a window-edge drag does not reallocate on every step.
pres_cap: [2][2]u32 = .{ .{ 0, 0 }, .{ 0, 0 } },
/// The slot `present` drew into, owed a publish by `drawFrameEnd`.
pres_slot: ?u1 = null,
pres_w: u32 = 0,
pres_h: u32 = 0,
pres_frame_id: u64 = 0,
/// A frame has been published: the presenter holds it, so a repeat of the
/// last target (`presentLastTarget`) has nothing to add.
pres_has_frame: bool = false,
/// The presenter generation this context was in when it was lost (T2616):
/// a rebuild waits until the presenter's is past it, so the new context
/// joins the presenter's NEW group rather than the dead one.
pres_lost_gen: u32 = 0,
/// Frames this pane drew over its own untaken one because the presenter was
/// not composing it (T2622), and frames dropped because the presenter did not
/// take the last one in time. Counted for the log line the acceptance harness
/// reads (`presCount`).
pres_reclaims: u64 = 0,
pres_drops: u64 = 0,

/// When this pane's grow-only GPU storage last changed size and whether the
/// last frame left any of it bigger than its size needs (T2974): the target,
/// the composition path's shared texture and swap chain, the slot textures.
/// Renderer thread only.
storage: storage_trim.Settle = .{},
/// The frame in progress trims: `surfaceSize` found the size settled and
/// storage oversized, and the frame redraws (`storageTrimResolve`), so every
/// grow-only surface this frame touches is rebuilt at a fresh allocation's
/// size.
storage_trim_now: bool = false,
/// `surfaceSize` found a trim due; `storageTrimResolve` takes it only if the
/// frame redraws (T3096).
storage_trim_due: bool = false,
/// The last frame left a cell buffer holding more than `buffer_slack` times
/// what it needs (T3098), which counts toward `storage.oversized` so the
/// settle trim comes back for it. Set by `noteCellStorage`.
cells_oversized: bool = false,

const DeviceState = struct {
    /// The context stopped answering: a driver reset or swap. Every GPU
    /// resource the renderer owns is dead with it.
    lost: bool = false,

    /// Rebuild attempts made since the loss, for the backoff schedule.
    attempts: u32 = 0,

    /// Earliest moment (`std.time.milliTimestamp`) the next attempt may run,
    /// or null for "now".
    next_attempt_ms: ?i64 = null,

    /// Frames presented, for the debug-only simulation hook.
    frames: u64 = 0,

    /// The debug-only simulation has already fired for this renderer.
    simulated: bool = false,

    /// Rebuild attempts still to fail on purpose (debug-only simulation).
    sim_failures_left: u32 = 0,

    /// Successful rebuilds, for the log line a harness reads.
    rebuilds: u32 = 0,

    /// When the loss was seen (`std.time.milliTimestamp`), for how long the
    /// rebuild has waited on the driver's reset to complete (T2891).
    lost_at_ms: i64 = 0,

    /// The reset has reported itself complete (or the wait hit its cap), so
    /// rebuild attempts may run. `gl_robust.settle`.
    settled: bool = false,

    /// The "still resetting" line was written for this loss.
    settle_logged: bool = false,

    /// What the reset status said when the loss was seen; `.none` for a loss
    /// that was not a driver reset. A driver-reported loss waits out
    /// `gl_robust.reset_settle_floor_ms` (T4040).
    loss: gl_robust.ResetStatus = .none,

    /// `driver_faults` when the current context was made (T4040).
    fault_mark: u32 = 0,

    /// Until when (`std.time.milliTimestamp`) a driver fault discards the
    /// rebuilt context, or null when it is not on probation (T4040).
    probation_until_ms: ?i64 = null,

    /// Rebuilt contexts a driver fault has discarded in a row
    /// (`gl_robust.max_fault_discards`).
    fault_discards: u32 = 0,

    /// Debug-only: the next probation check stages a driver fault.
    sim_fault_pending: bool = false,
};

/// NOTE: This is an error{}!OpenGL instead of just OpenGL for parity with
///       Metal, since it needs to be fallible so does this, even though it
///       can't actually fail.
pub fn init(alloc: Allocator, opts: rendererpkg.Options) error{}!OpenGL {
    return .{
        .alloc = alloc,
        .blending = opts.config.blending,
        .rt_surface = opts.rt_surface,
    };
}

pub fn deinit(self: *OpenGL) void {
    self.* = undefined;
}

/// 32-bit windows cross-compilation breaks with `.c` for some reason, so...
const gl_debug_proc_callconv =
    @typeInfo(
        @typeInfo(
            @typeInfo(
                gl.c.GLDEBUGPROC,
            ).optional.child,
        ).pointer.child,
    ).@"fn".calling_convention;

/// Driver faults the debug callback has seen (`gl_robust.isDriverFault`), and
/// the id of the latest, for the log line (T4040). A pane snapshots the count
/// when it rebuilds and reads it again on probation.
var driver_faults: std.atomic.Value(u32) = .init(0);
var driver_fault_id: std.atomic.Value(u32) = .init(0);

fn glDebugMessageCallback(
    src: gl.c.GLenum,
    typ: gl.c.GLenum,
    id: gl.c.GLuint,
    severity: gl.c.GLenum,
    len: gl.c.GLsizei,
    msg: [*c]const gl.c.GLchar,
    user_param: ?*const anyopaque,
) callconv(gl_debug_proc_callconv) void {
    _ = user_param;

    // T4040: a message that says the driver cannot back its context is
    // latched, so a pane on probation after a rebuild discards that context
    // instead of drawing on into it. Process-wide and atomic: without
    // GL_DEBUG_OUTPUT_SYNCHRONOUS the driver may call this from its own thread.
    if (gl_robust.isDriverFault(id, typ)) {
        driver_fault_id.store(id, .release);
        _ = driver_faults.fetchAdd(1, .acq_rel);
    }

    const src_str: []const u8 = switch (src) {
        gl.c.GL_DEBUG_SOURCE_API => "OpenGL API",
        gl.c.GL_DEBUG_SOURCE_WINDOW_SYSTEM => "Window System",
        gl.c.GL_DEBUG_SOURCE_SHADER_COMPILER => "Shader Compiler",
        gl.c.GL_DEBUG_SOURCE_THIRD_PARTY => "Third Party",
        gl.c.GL_DEBUG_SOURCE_APPLICATION => "User",
        gl.c.GL_DEBUG_SOURCE_OTHER => "Other",
        else => "Unknown",
    };

    const typ_str: []const u8 = switch (typ) {
        gl.c.GL_DEBUG_TYPE_ERROR => "Error",
        gl.c.GL_DEBUG_TYPE_DEPRECATED_BEHAVIOR => "Deprecated Behavior",
        gl.c.GL_DEBUG_TYPE_UNDEFINED_BEHAVIOR => "Undefined Behavior",
        gl.c.GL_DEBUG_TYPE_PORTABILITY => "Portability Issue",
        gl.c.GL_DEBUG_TYPE_PERFORMANCE => "Performance Issue",
        gl.c.GL_DEBUG_TYPE_MARKER => "Marker",
        gl.c.GL_DEBUG_TYPE_PUSH_GROUP => "Group Push",
        gl.c.GL_DEBUG_TYPE_POP_GROUP => "Group Pop",
        gl.c.GL_DEBUG_TYPE_OTHER => "Other",
        else => "Unknown",
    };

    const msg_str = msg[0..@intCast(len)];

    (switch (severity) {
        gl.c.GL_DEBUG_SEVERITY_HIGH => log.err(
            "[{d}] ({s}: {s}) {s}",
            .{ id, src_str, typ_str, msg_str },
        ),
        gl.c.GL_DEBUG_SEVERITY_MEDIUM => log.warn(
            "[{d}] ({s}: {s}) {s}",
            .{ id, src_str, typ_str, msg_str },
        ),
        gl.c.GL_DEBUG_SEVERITY_LOW => log.info(
            "[{d}] ({s}: {s}) {s}",
            .{ id, src_str, typ_str, msg_str },
        ),
        gl.c.GL_DEBUG_SEVERITY_NOTIFICATION => log.debug(
            "[{d}] ({s}: {s}) {s}",
            .{ id, src_str, typ_str, msg_str },
        ),
        else => log.warn(
            "UNKNOWN SEVERITY [{d}] ({s}: {s}) {s}",
            .{ id, src_str, typ_str, msg_str },
        ),
    });
}

/// The NUL-terminated string a GL context returns for `name`, or "" when the
/// context is too primitive to answer. Borrowed from GL memory, so callers copy
/// it (`gl_report.Str`) rather than hold it.
fn glString(name: gl.c.GLenum) []const u8 {
    const get = gl.glad.context.GetString orelse return "";
    const ptr = get(name) orelse return "";
    return std.mem.sliceTo(@as([*:0]const u8, @ptrCast(ptr)), 0);
}

/// Debug-only seam that makes a context REPORT an older version than it has, so
/// the too-old path can be exercised on a developer box (T1224). The failure it
/// stands in for - a Remote Desktop session, where the display driver offers
/// OpenGL 1.1 - cannot be produced any other way from outside the process, and
/// a startup refusal nobody has ever watched fire is a refusal nobody knows the
/// wording of. Format: `GHOZTTY_GL_FORCE_VERSION=1.1`. Never compiled into a
/// release build: an environment variable must not be able to stop a user's
/// terminal from opening.
fn forcedVersion() ?struct { major: u32, minor: u32 } {
    if (comptime !build_config.is_debug) return null;

    // Only ever applied to the SYSTEM implementation. The state being
    // simulated is "this machine's display driver is too old", and a seam that
    // also aged the fallback would make the fallback path untestable - the
    // retry would land on a context that reports 1.1 as well and the app would
    // refuse exactly as if nothing had been tried (T1251).
    if (comptime apprt.runtime == apprt.win32) {
        if (gl_loader.activeKind() != .system) return null;
    }

    const raw = std.process.getEnvVarOwned(
        std.heap.page_allocator,
        "GHOZTTY_GL_FORCE_VERSION",
    ) catch return null;
    defer std.heap.page_allocator.free(raw);
    if (raw.len == 0 or raw.len > 32) return null;

    var it = std.mem.splitScalar(u8, raw, '.');
    const major = std.fmt.parseInt(u32, it.next() orelse return null, 10) catch return null;
    const minor = std.fmt.parseInt(u32, it.next() orelse "0", 10) catch return null;
    log.warn("GL version forced to {d}.{d} (debug test hook)", .{ major, minor });
    return .{ .major = major, .minor = minor };
}

/// Prepares the provided GL context, loading it with glad.
fn prepareContext(getProcAddress: anytype) !void {
    const version = try gl.glad.load(getProcAddress);
    var major: u32 = @intCast(gl.glad.versionMajor(@intCast(version)));
    var minor: u32 = @intCast(gl.glad.versionMinor(@intCast(version)));
    errdefer gl.glad.unload();

    // Capture WHO is providing this context, not just which version. Over
    // Remote Desktop the answer is "GDI Generic / Microsoft Corporation", and
    // that pair is the difference between a bug report that explains itself
    // and one that says only `OpenGLOutdated` (T1224).
    var report: gl_report.Report = .{
        .vendor = gl_report.Str.of(glString(gl.c.GL_VENDOR)),
        .renderer = gl_report.Str.of(glString(gl.c.GL_RENDERER)),
        .version = gl_report.Str.of(glString(gl.c.GL_VERSION)),
    };
    if (forcedVersion()) |forced| {
        major = forced.major;
        minor = forced.minor;
    }
    report.major = major;
    report.minor = minor;
    gl_report.record(report);

    // A renderer that rasterizes on the CPU turns on low-power rendering for
    // the whole app (T1951): every present there is CPU time.
    low_power.setSoftware(
        low_power.isSoftwareRenderer(report.renderer.slice(), report.vendor.slice()),
        report.renderer.slice(),
        report.vendor.slice(),
    );

    log.info("loaded OpenGL {}.{} renderer=\"{s}\" vendor=\"{s}\" impl={s}", .{
        major,
        minor,
        report.renderer.slice(),
        report.vendor.slice(),
        if (comptime apprt.runtime == apprt.win32)
            gl_loader.activeKind().label()
        else
            "system",
    });

    // Need to check version before trying to enable it
    if (report.belowFloor()) {
        log.warn(
            "OpenGL version is too old. Ghoztty requires OpenGL {d}.{d}",
            .{ MIN_VERSION_MAJOR, MIN_VERSION_MINOR },
        );
        return error.OpenGLOutdated;
    }

    // Enable debug output for the context.
    try gl.enable(gl.c.GL_DEBUG_OUTPUT);

    // Register our debug message callback with the OpenGL context.
    gl.glad.context.DebugMessageCallback.?(glDebugMessageCallback, null);

    // Enable SRGB framebuffer for linear blending support.
    try gl.enable(gl.c.GL_FRAMEBUFFER_SRGB);
}

/// This is called early right after surface creation.
pub fn surfaceInit(surface: *apprt.Surface) !void {
    switch (apprt.runtime) {
        else => @compileError("unsupported app runtime for OpenGL"),

        // GTK uses global OpenGL context so we load from null.
        apprt.gtk,
        => try prepareContext(null),

        apprt.embedded => {
            // TODO(mitchellh): this does nothing today to allow libghostty
            // to compile for OpenGL targets but libghostty is strictly
            // broken for rendering on this platforms.
        },

        apprt.win32 => {
            // For Win32/WGL, make the context current on the main thread.
            // It stays current through Renderer.init() and finalizeSurfaceInit()
            // so OpenGL resources (shaders, textures, buffers) can be created.
            // It will be released in finalizeSurfaceInit (displayRealized)
            // right before the renderer thread is spawned.
            const hdc = surface.hdc orelse return error.InvalidSurface;
            const hglrc = surface.hglrc orelse return error.InvalidSurface;

            if (gl_loader.active().makeCurrent(hdc, hglrc) == 0)
                return error.WGLMakeCurrentFailed;

            // Load GL functions through the implementation `gl_loader`
            // chose. Passing null here would send GLAD to its own built-in
            // loader, which does its own `LoadLibraryA("opengl32.dll")` and
            // would undo the runtime selection entirely (T1251).
            // Explicitly typed so glad's loader dispatch matches on the type
            // rather than falling through to its `@ptrCast` branch.
            const loader: gl_loader.GladLoadFn = gl_loader.gladLoad;
            try prepareContext(loader);

            // NOTE: We intentionally do NOT release the context here.
            // Renderer.init() needs a current GL context to create resources.
            // The context is released in finalizeSurfaceInit/displayRealized.
        },
    }

    // These are very noisy so this is commented, but easy to uncomment
    // whenever we need to check the OpenGL extension list
    // if (builtin.mode == .Debug) {
    //     var ext_iter = try gl.ext.iterator();
    //     while (try ext_iter.next()) |ext| {
    //         log.debug("OpenGL extension available name={s}", .{ext});
    //     }
    // }
}

/// This is called just prior to spinning up the renderer
/// thread for final main thread setup requirements.
pub fn finalizeSurfaceInit(self: *const OpenGL, surface: *apprt.Surface) !void {
    _ = self;
    _ = surface;

    // On Win32, release the WGL context from the main thread so the
    // renderer thread can make it current in threadEnter. The context
    // was kept current since surfaceInit to allow Renderer.init() to
    // create GL resources.
    if (comptime apprt.runtime == apprt.win32) {
        _ = gl_loader.active().makeCurrent(null, null);
    }
}

/// Callback called by renderer.Thread when it begins.
pub fn threadEnter(self: *const OpenGL, surface: *apprt.Surface) !void {
    _ = self;

    switch (apprt.runtime) {
        else => @compileError("unsupported app runtime for OpenGL"),

        apprt.gtk => {
            // GTK doesn't support threaded OpenGL operations as far as I can
            // tell, so we use the renderer thread to setup all the state
            // but then do the actual draws and texture syncs and all that
            // on the main thread. As such, we don't do anything here.
        },

        apprt.embedded => {
            // TODO(mitchellh): this does nothing today to allow libghostty
            // to compile for OpenGL targets but libghostty is strictly
            // broken for rendering on this platforms.
        },

        apprt.win32 => {
            // Make the WGL context current on the renderer thread.
            const hdc = surface.hdc orelse return error.InvalidSurface;
            const hglrc = surface.hglrc orelse return error.InvalidSurface;

            if (gl_loader.active().makeCurrent(hdc, hglrc) == 0)
                return error.WGLMakeCurrentFailed;

            // Reload GL functions on this thread since OpenGL is
            // thread-local state. Same loader as the main thread used, so a
            // pane never ends up half on one implementation and half on the
            // other.
            // Explicitly typed so glad's loader dispatch matches on the type
            // rather than falling through to its `@ptrCast` branch.
            const loader: gl_loader.GladLoadFn = gl_loader.gladLoad;
            try prepareContext(loader);

            // The OS thread is pooled (T2644, `os/reusable_thread.zig`): it
            // may have rendered another pane before this one, so per-thread
            // state starts over here rather than at thread creation.
            reset_status_resolved = false;
            reset_status_fn = null;
            perf.reset();
        },
    }
}

/// Callback called by renderer.Thread when it exits.
pub fn threadExit(self: *const OpenGL) void {
    // Used only by the win32 branch; see drawFrameEnd for the `&` idiom.
    _ = &self;
    switch (apprt.runtime) {
        else => @compileError("unsupported app runtime for OpenGL"),

        apprt.gtk => {
            // We don't need to do any unloading for GTK because we may
            // be sharing the global bindings with other windows.
        },

        apprt.embedded => {
            // TODO: see threadEnter
        },

        apprt.win32 => {
            // The presenter's GL names and interop device belong to this
            // context, so they go while it is still current.
            if (self.comp) |p| {
                compRetract(self);
                p.deinit();
                self.alloc.destroy(p);
            }
            // T2615: off the presenter first, then the slot textures and
            // fences go while this context is current.
            if (self.rt_surface.present_link) |l| presRetire(self, l);
            // T2980: the thumbnail and corner-probe objects. In the window
            // presenter's share group the renderbuffers and the pixel buffer
            // are shared objects, so the context's own deletion does not
            // reclaim them: they lived until the WINDOW closed, one set per
            // pane ever closed in it. A lost context left these null
            // (`markLost`), so nothing here names another context's objects.
            releaseCaptureObjects(self);
            // Release the WGL context from the renderer thread.
            _ = gl_loader.active().makeCurrent(null, null);
        },
    }
}

pub fn displayRealized(self: *const OpenGL) void {
    _ = self;

    switch (apprt.runtime) {
        apprt.gtk => prepareContext(null) catch |err| {
            log.warn(
                "Error preparing GL context in displayRealized, err={}",
                .{err},
            );
        },

        apprt.win32 => {
            // Release the WGL context from the main thread so the
            // renderer thread can make it current in threadEnter.
            // The context was kept current since surfaceInit to allow
            // Renderer.init() to create GL resources.
            _ = gl_loader.active().makeCurrent(null, null);
        },

        else => @compileError("only GTK should be calling displayRealized"),
    }
}

/// Actions taken before doing anything in `drawFrame`.
///
/// On Win32, stamps the frame's start on the resize trace (T2577).
pub fn drawFrameStart(self: *OpenGL) void {
    self.traceStage("draw-begin");
}

/// A stage of this frame on the Win32 resize trace (T2577); nothing elsewhere.
pub fn traceStage(self: *const OpenGL, comptime what: []const u8) void {
    if (comptime apprt.runtime != apprt.win32) {
        _ = &self;
        return;
    }
    self.rt_surface.traceStage(what);
    gl_trace.stage(self.traceId(), what);
    if (comptime std.mem.eql(u8, what, "finish-begin")) sim.stall(&self.device);
}

/// This pane on the GPU flight recorder (T4680).
fn traceId(self: *const OpenGL) u32 {
    return gl_trace.paneId(self.rt_surface.hwnd);
}

const ResizeFix = enum { off, rebind, twice, verify };
var resize_fix_state: ?ResizeFix = null;

/// `GHOZTTY_RESIZE_FIX` (T2485 D22): `rebind` by default (run67: black
/// frames 9 -> 0 against run65 off, no cost to the glide); `off` for an A/B,
/// `twice` for the alternative that presents the frame again (black 0 too, but
/// gaps 4 -> 20, run66). `verify` is a diagnostic: the rebind plus a read-back
/// of the back buffer's far corner before each first swap at a new size,
/// retried and then dropped when stale, with a `stack trace verify` line. It
/// showed the near-full window's black strips are NOT a stale back buffer
/// (20261101-004809: 153 of 153 first swaps landed whole). Read once.
fn resizeFix() ResizeFix {
    if (resize_fix_state) |v| return v;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_RESIZE_FIX") catch null;
    defer if (raw) |r| std.heap.page_allocator.free(r);
    const v = parseResizeFix(raw);
    resize_fix_state = v;
    return v;
}

fn parseResizeFix(raw: ?[]const u8) ResizeFix {
    const r = raw orelse return .rebind;
    return std.meta.stringToEnum(ResizeFix, std.mem.trim(u8, r, " \t\r\n")) orelse .rebind;
}

/// How many times `landBackBuffer` re-makes the context current and blits
/// again before it gives up on a frame.
const verify_retries: u8 = 3;

/// Has the back buffer taken the whole blit? Its colour against the target's
/// at the same pixel; alpha is left out, since the window's default
/// framebuffer may have none. A back buffer still at the old size reads
/// nothing there (black, or whatever is outside the drawable).
fn cornerLanded(target_px: [4]u8, back_px: [4]u8) bool {
    return std.mem.eql(u8, target_px[0..3], back_px[0..3]);
}

/// Blit `target` until the back buffer's far corner holds it (T2485 D22),
/// re-making the context current before each retry. Returns the attempt that
/// landed (0 = the blit `present` already made), or `verify_retries + 1` when
/// none did. Renderer thread, Win32 swap path only.
fn landBackBuffer(self: *OpenGL, hdc: anytype, target: Target) u8 {
    if (target.width == 0 or target.height == 0) return 0;
    const x: gl.c.GLint = @intCast(target.width - 1);
    const y: gl.c.GLint = @intCast(target.height - 1);
    const probe = self.probeFbo() orelse return 0;
    var attempt: u8 = 0;
    while (true) : (attempt += 1) {
        const px = probeCorner(probe, target.framebuffer.id, x, y);
        if (cornerLanded(px[0], px[1])) return attempt;
        if (attempt == verify_retries) return attempt + 1;
        const api = gl_loader.active();
        _ = api.makeCurrent(hdc, api.getCurrentContext());
        self.present(target) catch return verify_retries + 1;
    }
}

/// The 2x1 plain-RGBA framebuffer the corner check copies into, made on
/// first use. Null when it cannot be made: the check then passes, as before
/// it existed.
fn probeFbo(self: *OpenGL) ?gl.Framebuffer {
    if (self.probe_fbo) |f| return f;
    const rbo = gl.Renderbuffer.create() catch return null;
    const fbo = gl.Framebuffer.create() catch return null;
    {
        const rb = rbo.bind() catch return null;
        defer rb.unbind();
        rb.storage(.rgba, 2, 1) catch return null;
    }
    {
        const fb = fbo.bind(.framebuffer) catch return null;
        defer fb.unbind();
        fb.renderbuffer(.color0, rbo) catch return null;
    }
    self.probe_rbo = rbo;
    self.probe_fbo = fbo;
    return fbo;
}

/// Pixel (x, y) of the target and of the window's back buffer, copied raw
/// into the probe's two pixels and read from there. Both go through the same
/// blit with sRGB conversion off, the way `present` copies, so an sRGB target
/// and a linear back buffer read as equal when they hold the same bytes.
fn probeCorner(probe: gl.Framebuffer, target_fbo: gl.c.GLuint, x: gl.c.GLint, y: gl.c.GLint) [2][4]u8 {
    const ctx = &gl.glad.context;
    var px: [2][4]u8 = .{ .{ 0, 0, 0, 0 }, .{ 0, 0, 0, 0 } };
    gl.disable(gl.c.GL_FRAMEBUFFER_SRGB) catch return px;
    defer gl.enable(gl.c.GL_FRAMEBUFFER_SRGB) catch {};
    ctx.BindFramebuffer.?(gl.c.GL_DRAW_FRAMEBUFFER, probe.id);
    ctx.BindFramebuffer.?(gl.c.GL_READ_FRAMEBUFFER, target_fbo);
    ctx.ReadBuffer.?(gl.c.GL_COLOR_ATTACHMENT0);
    ctx.BlitFramebuffer.?(x, y, x + 1, y + 1, 0, 0, 1, 1, gl.c.GL_COLOR_BUFFER_BIT, gl.c.GL_NEAREST);
    ctx.BindFramebuffer.?(gl.c.GL_READ_FRAMEBUFFER, 0);
    ctx.ReadBuffer.?(gl.c.GL_BACK);
    ctx.BlitFramebuffer.?(x, y, x + 1, y + 1, 1, 0, 2, 1, gl.c.GL_COLOR_BUFFER_BIT, gl.c.GL_NEAREST);
    ctx.BindFramebuffer.?(gl.c.GL_READ_FRAMEBUFFER, probe.id);
    ctx.ReadBuffer.?(gl.c.GL_COLOR_ATTACHMENT0);
    ctx.PixelStorei.?(gl.c.GL_PACK_ALIGNMENT, 1);
    ctx.ReadPixels.?(0, 0, 2, 1, gl.c.GL_RGBA, gl.c.GL_UNSIGNED_BYTE, &px);
    ctx.BindFramebuffer.?(gl.c.GL_READ_FRAMEBUFFER, 0);
    ctx.BindFramebuffer.?(gl.c.GL_DRAW_FRAMEBUFFER, 0);
    return px;
}

test "the D22 verify reads a back buffer as landed only when its colour is the target's" {
    try std.testing.expect(cornerLanded(.{ 30, 30, 36, 255 }, .{ 30, 30, 36, 0 }));
    try std.testing.expect(!cornerLanded(.{ 30, 30, 36, 255 }, .{ 0, 0, 0, 255 }));
    try std.testing.expect(!cornerLanded(.{ 30, 30, 36, 255 }, .{ 30, 30, 37, 255 }));
    try std.testing.expectEqual(ResizeFix.rebind, parseResizeFix(null));
    try std.testing.expectEqual(ResizeFix.rebind, parseResizeFix("bogus"));
    try std.testing.expectEqual(ResizeFix.verify, parseResizeFix("verify"));
    try std.testing.expectEqual(ResizeFix.off, parseResizeFix("off\r\n"));
    try std.testing.expectEqual(ResizeFix.twice, parseResizeFix("twice"));
}

/// Actions taken after `drawFrame` is done.
///
/// On Win32 with double-buffered WGL, swap the front/back buffers
/// so the rendered frame appears on screen.
pub fn drawFrameEnd(self: *OpenGL) void {
    if (comptime apprt.runtime != apprt.win32) {
        // `_ = &self` rather than `_ = self`: on win32 `self` IS used below,
        // and a plain discard of a parameter that the function also uses is a
        // "pointless discard" compile error.
        _ = &self;
        return;
    }

    const hdc = gl_loader.active().getCurrentDC();
    // T2615: on the window presenter path there is no swap. The frame goes
    // to the presenter, which composes every pane and swaps once; a frame the
    // layout outran is not dropped either, because the presenter crops or
    // fills it to the pane's rectangle as it stands at compose time.
    if (self.rt_surface.present_link) |l| {
        self.presPublish(l);
        if (hdc != null) self.checkDevice();
        perf.frame(self.rt_surface, 0);
        return;
    }
    var swap_ns: u64 = 0;
    // T2418 experiment (`resize_paint.presentRetireOn`): the size check, the
    // swap and the GPU's retirement of it, all before the layout may move us.
    const retire = resize_paint.presentRetireOn();
    if (retire) resize_paint.present_gate.lockShared();
    defer if (retire) resize_paint.present_gate.unlockShared();
    // T2418: a frame the layout outran is dropped, not swapped. Its pixels are
    // for the size the pane had when the frame began, and the swap would put
    // them at the place the pane has now: the divider drag's doubled first
    // column, and a blit over the gutter the window has just painted. The
    // resize that changed the size already asked for the next frame, and the
    // layout's frame wait keeps waiting, since this one reports its old size.
    if (hdc != null and self.frameOutlivedItsWindow(hdc.?)) {
        // The composition path still owes the interop unlock (T2466). The
        // chain keeps showing an older frame than the target just written,
        // so a repeat of that target is no longer a no-op (T2977).
        if (self.comp) |p| {
            p.shows_last_target = false;
            p.end(false) catch |err| self.compFail(err);
        }
        log.debug("frame dropped: the window was resized while it was drawn", .{});
        self.rt_surface.tracePresent(self.drawn_client, false);
        return;
    }
    if (hdc != null) {
        // T1458: time the present itself, not just the gap between presents.
        // `max_gap_ms` below cannot tell "idle, nothing to draw" from "the
        // present blocked", and on a streamed/virtual display the present is
        // the leading suspect: the frame renders on one adapter and has to
        // reach a virtual display owned by another driver. `perf.now()` is a
        // no-op when telemetry is off, so this costs one branch per frame.
        // T2485 D22 `verify` (opt-in diagnostic): did the back buffer take
        // the whole blit of a first frame at a new size? Read the far corner
        // back; still stale after the retries, the swap is dropped, so the
        // strip keeps the background `fillUncoveredStrips` laid there, and the
        // next frame checks again.
        if (self.comp == null and resizeFix() == .verify and
            (self.resize_first_frame or self.resize_verify_pending))
        {
            if (self.last_target) |t| {
                const tries = self.landBackBuffer(hdc.?, t);
                self.rt_surface.traceVerify(self.drawn_client, tries, tries <= verify_retries);
                if (tries > verify_retries) {
                    self.resize_verify_pending = true;
                    self.rt_surface.tracePresent(self.drawn_client, false);
                    return;
                }
            }
            self.resize_verify_pending = false;
        }
        // T2666: a frame the window is gathering into one burst waits here
        // for its release (bounded), drawn and ready.
        self.rt_surface.holdSwap(self.drawn_client);
        const swap_start = perf.now();
        self.traceStage("swap-begin");
        self.rt_surface.traceSwapBegin();
        if (self.comp) |p| {
            const before = p.presents;
            if (p.end(true)) |_| {
                // T2977: a frame this pass wrote is now on screen. A pass that
                // wrote nothing (a skipped repeat) leaves the chain as it was.
                if (p.presents != before) p.shows_last_target = self.comp_wrote_target;
            } else |err| self.compFail(err);
        } else {
            _ = gl_loader.active().swapBuffers(hdc);
        }
        if (retire) gl.finish();
        self.rt_surface.tracePresent(self.drawn_client, true);
        // T2485 D22 experiment: present the first frame at a new size twice,
        // so the second swap lands in a back buffer the driver has resized.
        if (self.resize_first_frame and resizeFix() == .twice and self.comp == null) {
            self.resize_first_frame = false;
            if (self.last_target) |t| {
                self.present(t) catch {};
                _ = gl_loader.active().swapBuffers(hdc);
                self.rt_surface.tracePresent(self.drawn_client, true);
            }
        }
        if (swap_start) |start| {
            if (perf.now()) |end| swap_ns = end.since(start);
        }

        gl_trace.end(self.traceId(), .present);
        // T1690: once per presented frame, ask whether the device is still
        // there. Only where this thread has the context current — the reset
        // status belongs to the context, not to the process.
        self.checkDevice();
    }
    perf.frame(self.rt_surface, swap_ns);
}

// -------------------------------------------------------------------------
// Lost-device recovery (T1690). See `gl_robust.zig` for the why; this is the
// renderer-thread half that notices a loss and builds a new context. The GPU
// resources the generic renderer owns are rebuilt by
// `GenericRenderer.recoverLostContext`, which drives these.
// -------------------------------------------------------------------------

/// `glGetGraphicsResetStatus`, resolved once per thread and again after every
/// rebuild. Per thread for the same reason the glad context is: a GL entry
/// point is only meaningful where the context it came from is current.
threadlocal var reset_status_fn: ?*const fn () callconv(.winapi) u32 = null;
threadlocal var reset_status_resolved: bool = false;

fn resetStatusFn() ?*const fn () callconv(.winapi) u32 {
    if (comptime apprt.runtime != apprt.win32) return null;
    if (!reset_status_resolved) {
        reset_status_resolved = true;
        const api = gl_loader.active();
        const p = api.proc("glGetGraphicsResetStatus") orelse
            api.proc("glGetGraphicsResetStatusARB");
        reset_status_fn = if (p) |f| @ptrCast(f) else null;
    }
    return reset_status_fn;
}

/// Debug-only seams that let an acceptance script drive the recovery path on
/// a box whose driver nobody is going to reset on purpose (T1690), the same
/// pattern and the same rule as `GHOZTTY_GL_FORCE_VERSION`: never compiled into
/// a release build.
///
/// - `GHOZTTY_GL_SIMULATE_RESET_AFTER=<n>`: after the n-th presented frame,
///   report the context as lost. The rebuild that follows is entirely real —
///   the live context is deleted and a new one created — so what it proves is
///   that the renderer draws again from a brand-new context.
/// - `GHOZTTY_GL_SIMULATE_REBUILD_FAILURES=<k>`: after a simulated loss, the
///   first k rebuild attempts OF EACH PANE fail, which is the shape of a driver
///   swap that leaves the machine without usable OpenGL for a while. Per pane
///   rather than per process so the outcome is deterministic however many
///   panes are open.
/// - `GHOZTTY_GL_SIMULATE_RESET_SETTLE_MS=<ms>` (T2891): after a simulated
///   loss, the dead context keeps reporting `guilty` for that long, the shape
///   of a driver still in its timeout-detection-and-recovery. The rebuild
///   must wait it out (or hit `gl_robust.reset_settle_cap_ms`).
/// - `GHOZTTY_GL_SIMULATE_REBUILD_OOM=<k>` (T2891): the first k rebuilds in
///   the process come up "out of memory", which must discard the new context
///   and retry rather than draw into it.
///
/// With `GHOZTTY_GL_SIMULATE_RESET_SETTLE_MS` set (even to 0) the simulated
/// loss is a `guilty` one, so it also waits out the floor (T4040); `0` is
/// the 2026-12-02 shape, a dead context that reads complete at once.
///
/// - `GHOZTTY_GL_SIMULATE_LATE_FAULT=<k>` (T4040): the first k rebuilds in
///   the process see a driver fault (GL_OUT_OF_MEMORY) reported through the
///   debug callback on their first frame, after the rebuild itself came up
///   clean. The pane must discard that context rather than draw on.
const sim = struct {
    var loaded: bool = false;
    var reset_after: ?u64 = null;
    var rebuild_failures: u32 = 0;
    var settle_ms: ?u64 = null;
    /// T4680: the first loss is preceded by a `glFinish` this long, the shape
    /// of a hung GPU. Process-wide, so exactly one pane is the one that hung.
    var stall_ms: ?u64 = null;
    /// This renderer thread's pane hung, so its next check reports the loss:
    /// its n-th frame may be a repeat, which has no `glFinish` to hang in.
    threadlocal var stalled: bool = false;
    /// Process-wide (not per pane): rebuilds still to report GL_OUT_OF_MEMORY.
    var rebuild_oom: u32 = 0;
    /// Process-wide: rebuilds still to see a late driver fault.
    var late_fault: u32 = 0;
    var lock: std.Thread.Mutex = .{};

    fn takeLateFault() bool {
        if (comptime !build_config.is_debug) return false;
        lock.lock();
        defer lock.unlock();
        if (late_fault == 0) return false;
        late_fault -= 1;
        return true;
    }

    fn stall(d: *const DeviceState) void {
        if (comptime !build_config.is_debug) return;
        load();
        if (d.lost or d.simulated or d.frames == 0) return;
        lock.lock();
        const ms = stall_ms orelse 0;
        stall_ms = null;
        lock.unlock();
        if (ms == 0) return;
        std.Thread.sleep(ms * std.time.ns_per_ms);
        stalled = true;
    }

    fn load() void {
        if (comptime !build_config.is_debug) return;
        lock.lock();
        defer lock.unlock();
        if (loaded) return;
        loaded = true;
        reset_after = envInt("GHOZTTY_GL_SIMULATE_RESET_AFTER");
        if (envInt("GHOZTTY_GL_SIMULATE_REBUILD_FAILURES")) |k|
            rebuild_failures = @intCast(@min(k, 1000));
        settle_ms = envInt("GHOZTTY_GL_SIMULATE_RESET_SETTLE_MS");
        stall_ms = envInt("GHOZTTY_GL_SIMULATE_RESET_STALL_MS");
        if (envInt("GHOZTTY_GL_SIMULATE_REBUILD_OOM")) |k|
            rebuild_oom = @intCast(@min(k, 1000));
        if (envInt("GHOZTTY_GL_SIMULATE_LATE_FAULT")) |k|
            late_fault = @intCast(@min(k, 1000));
    }

    fn envInt(name: []const u8) ?u64 {
        const raw = std.process.getEnvVarOwned(std.heap.page_allocator, name) catch return null;
        defer std.heap.page_allocator.free(raw);
        return std.fmt.parseInt(u64, std.mem.trim(u8, raw, " \t\r\n"), 10) catch null;
    }
};

fn checkDevice(self: *OpenGL) void {
    if (comptime apprt.runtime != apprt.win32) return;
    if (self.device.lost) return;
    self.device.frames +%= 1;

    // T2616: the window presenter rebuilt its context after a loss it, or
    // another pane, saw first. This context is in the group it left, so it
    // goes too, without reporting: the presenter already knows.
    if (self.rt_surface.present_link) |l| if (l.stale()) {
        self.markLost("the window presenter rebuilt its context", false, .none);
        return;
    };

    // T4040: a driver fault during this frame, on a context still on
    // probation after its rebuild.
    if (self.probationFault()) return;

    if (comptime build_config.is_debug) {
        sim.load();
        if (!self.device.simulated) if (sim.reset_after) |n| {
            if (self.device.frames >= n or sim.stalled) {
                self.device.simulated = true;
                // With a settle knob the simulated loss is the driver's
                // (`guilty`), so it waits out the floor as well (T4040).
                self.markLost(
                    "simulated (debug test hook)",
                    true,
                    if (sim.settle_ms != null) .guilty else .none,
                );
                self.device.sim_failures_left = sim.rebuild_failures;
                return;
            }
        };
    }

    const get = resetStatusFn() orelse return;
    const status = gl_robust.ResetStatus.fromGl(get());
    if (status.lost()) self.markLost(@tagName(status), true, status);
}

/// Whether the driver has reported a fault (`gl_robust.isDriverFault`) since
/// this pane's context was rebuilt, while it is still on probation (T4040).
/// If so the context is marked lost, as a driver reset, and the caller must
/// not draw into it. A probation that runs out clean ends the discard streak.
fn probationFault(self: *OpenGL) bool {
    if (comptime apprt.runtime != apprt.win32) return false;
    if (self.device.lost) return false;
    const until = self.device.probation_until_ms orelse return false;

    if (comptime build_config.is_debug) {
        if (self.device.sim_fault_pending) {
            self.device.sim_fault_pending = false;
            log.err("[1285] (OpenGL API: Error) GL_OUT_OF_MEMORY error generated. (simulated, debug test hook)", .{});
            driver_fault_id.store(gl_robust.GL_OUT_OF_MEMORY, .release);
            _ = driver_faults.fetchAdd(1, .acq_rel);
        }
    }

    if (driver_faults.load(.acquire) != self.device.fault_mark) {
        self.device.probation_until_ms = null;
        if (self.device.fault_discards >= gl_robust.max_fault_discards) {
            log.warn(
                "the driver reported a fault ([{d}]) after rebuild {d}, but {d} rebuilt contexts in a row were discarded already; keeping this one",
                .{ driver_fault_id.load(.acquire), self.device.rebuilds, self.device.fault_discards },
            );
            self.device.fault_discards = 0;
            return false;
        }
        self.device.fault_discards += 1;
        var buf: [96]u8 = undefined;
        const why = std.fmt.bufPrint(
            &buf,
            "the driver reported a fault ([{d}]) after the rebuild",
            .{driver_fault_id.load(.acquire)},
        ) catch "the driver reported a fault after the rebuild";
        self.markLost(why, true, .unknown);
        return true;
    }

    if (std.time.milliTimestamp() >= until) {
        self.device.probation_until_ms = null;
        self.device.fault_discards = 0;
    }
    return false;
}

/// Called before a frame draws anything (T4040): a context the driver has
/// faulted on since its rebuild is discarded here rather than drawn into -
/// on 2026-12-02 the frames drawn after the OOM ended inside the driver.
/// True means do not draw; the renderer thread rebuilds next.
pub fn faultBeforeDraw(self: *OpenGL) bool {
    return self.probationFault();
}

/// `report`: on the window presenter path, tell the presenter, which owns
/// the share group and rebuilds first (T2616). False when the loss IS the
/// presenter's rebuild. `loss`: the reset status that reported it, `.none`
/// when it was not a driver reset (T4040).
fn markLost(self: *OpenGL, why: []const u8, report: bool, loss: gl_robust.ResetStatus) void {
    self.device.lost = true;
    self.device.attempts = 0;
    self.device.next_attempt_ms = null;
    self.device.lost_at_ms = std.time.milliTimestamp();
    self.device.settled = false;
    self.device.settle_logged = false;
    self.device.loss = loss;
    gl_robust.reportLoss(loss);
    self.device.probation_until_ms = null;

    // Everything below names objects in the dead context. They are dropped,
    // never deleted: once a new context exists those names can belong to ITS
    // objects, and deleting them would destroy live resources.
    self.last_target = null;
    self.snap_fbo = null;
    self.snap_rbo = null;
    self.probe_fbo = null;
    self.probe_rbo = null;
    self.snap_w = 0;
    self.snap_h = 0;
    self.snap_pbo = 0;
    self.snap_pbo_len = 0;
    self.snap_pending = null;
    if (self.comp) |p| {
        compRetract(self);
        p.abandon();
        self.alloc.destroy(p);
        self.comp = null;
    }
    // The rebuilt context gets to choose its path again.
    self.comp_tried = false;
    self.comp_retry_at_ms = 0;
    self.comp_retries = 0;

    // The window presenter path (T2616): the FBO, the slot sizes and the
    // owed publish all name the dead group's objects. The link's own slot
    // textures and fences are dropped by `rejoin`, once rebuilt.
    self.pres_fbo = null;
    self.pres_cap = .{ .{ 0, 0 }, .{ 0, 0 } };
    self.pres_slot = null;
    self.pres_has_frame = false;
    if (self.rt_surface.present_link) |l| {
        self.pres_lost_gen = l.gen;
        if (report) l.reportLost();
    }

    log.warn("graphics device lost ({s}); rebuilding this pane's renderer pane={d}", .{ why, self.traceId() });
    if (report) gl_trace.report(self.traceId(), why);
}

/// The new context came up but the renderer could not rebuild its resources
/// in it (shader compile, buffer allocation). Treat it as still lost and try
/// the whole rebuild again on the backoff.
pub fn markRebuildIncomplete(self: *OpenGL) void {
    self.device.lost = true;
    self.device.next_attempt_ms = std.time.milliTimestamp() +
        gl_robust.retryDelayMs(self.device.attempts);
}

/// What the dead context's reset status says now (T2891), with the debug-only
/// `GHOZTTY_GL_SIMULATE_RESET_SETTLE_MS` standing in for a reset that is still
/// running for that long after the loss. A context with no reset-status entry
/// point (not robust) has nothing to wait on.
fn deadContextStatus(self: *const OpenGL, waited_ms: i64) gl_robust.ResetStatus {
    if (comptime build_config.is_debug) {
        if (self.device.simulated) if (sim.settle_ms) |ms| {
            if (waited_ms < @as(i64, @intCast(@min(ms, std.math.maxInt(i32))))) return .guilty;
        };
    }
    if (self.rt_surface.hglrc == null) return .none;
    const get = resetStatusFn() orelse return .none;
    return gl_robust.ResetStatus.fromGl(get());
}

/// A rebuilt context that is not usable yet (T2891): the driver answered the
/// rebuild's allocations with GL_OUT_OF_MEMORY, or the new context is itself
/// reporting a reset. Drains the GL error queue. Drawing on into such a
/// context is what took an access violation inside the driver; the caller
/// discards it and retries on the backoff instead.
pub fn rebuildFault(self: *OpenGL) ?[]const u8 {
    if (comptime apprt.runtime != apprt.win32) return null;
    if (comptime build_config.is_debug) {
        sim.load();
        if (sim.rebuild_oom > 0) {
            sim.lock.lock();
            defer sim.lock.unlock();
            if (sim.rebuild_oom > 0) {
                sim.rebuild_oom -= 1;
                return "GL_OUT_OF_MEMORY (simulated)";
            }
        }
    }
    var oom = false;
    var i: usize = 0;
    while (i < 32) : (i += 1) {
        gl.errors.getError() catch |err| {
            if (err == error.OutOfMemory) oom = true;
            continue;
        };
        break;
    }
    if (oom) return "GL_OUT_OF_MEMORY";
    if (resetStatusFn()) |get| {
        const status = gl_robust.ResetStatus.fromGl(get());
        if (status.lost()) return "the new context reports a reset";
    }
    // T4040: the driver said so through the debug callback while the rebuild
    // made its shaders and frames (on 12-02, seven framebuffer software
    // fallbacks within 8ms of the rebuild) - none of which is a GL error.
    // The next attempt waits out the floor again, as after a reset.
    if (driver_faults.load(.acquire) != self.device.fault_mark and
        self.device.fault_discards < gl_robust.max_fault_discards)
    {
        self.device.fault_discards += 1;
        self.device.probation_until_ms = null;
        self.device.loss = .unknown;
        gl_robust.reportLoss(.unknown);
        self.device.lost_at_ms = std.time.milliTimestamp();
        self.device.settled = false;
        self.device.settle_logged = false;
        return "the driver reported a fault while it was rebuilt";
    }
    return null;
}

/// Whether the context was lost and has not been rebuilt yet.
pub fn contextLost(self: *const OpenGL) bool {
    return self.device.lost;
}

/// Milliseconds until the next rebuild attempt may run: 0 when one is due now,
/// null when nothing is lost.
pub fn rebuildDelayMs(self: *const OpenGL) ?u64 {
    if (!self.device.lost) return null;
    const next = self.device.next_attempt_ms orelse return 0;
    const now = std.time.milliTimestamp();
    if (now >= next) return 0;
    return @intCast(next - now);
}

/// Replace the dead context with a new one on the same window and make it
/// current on this (the renderer) thread. The caller has already released
/// every GPU resource it held in the old one, while the old one was still
/// current. On failure the next attempt is scheduled on the backoff and the
/// error returned; the caller tries again when `rebuildDelayMs` says so.
pub fn rebuildContext(self: *OpenGL) !void {
    if (comptime apprt.runtime != apprt.win32) return error.Unsupported;

    // T2616: on the window presenter path the new context joins the
    // presenter's group, and the presenter rebuilds its own first. Until it
    // has, a context made now would join the dead group: come back shortly,
    // without spending an attempt, since nothing has failed.
    const link = self.rt_surface.present_link;
    if (link) |l| if (!l.presenterPast(self.pres_lost_gen)) {
        self.device.next_attempt_ms = std.time.milliTimestamp() + pres_rebuild_poll_ms;
        return error.WaitingForWindowPresenter;
    };

    // T2891: not while the driver is still resetting. The dead context is
    // still current here (the caller released its resources in it), which is
    // the one place its reset status can be asked. Waiting spends no attempt.
    if (!self.device.settled) {
        const now = std.time.milliTimestamp();
        const waited = now - self.device.lost_at_ms;
        const status = self.deadContextStatus(waited);
        gl_robust.pollReset(status);
        switch (gl_robust.settle(self.device.loss, status, waited)) {
            .wait => {
                if (!self.device.settle_logged) {
                    self.device.settle_logged = true;
                    // The status the wait is on: the dead context's own, or,
                    // once that reads complete, the loss that started it -
                    // the floor (T4040).
                    log.warn(
                        "graphics device is still resetting ({s}); waiting for the driver to finish before rebuilding",
                        .{@tagName(if (status.lost()) status else self.device.loss)},
                    );
                }
                self.device.next_attempt_ms = now + gl_robust.reset_settle_poll_ms;
                return error.WaitingForDeviceReset;
            },
            .rebuild => {
                self.device.settled = true;
                if (self.device.settle_logged) log.warn(
                    "graphics device reset {s} after {d}ms; rebuilding",
                    .{ if (status.lost()) "never reported completion" else "completed", waited },
                );
            },
        }
    }

    // Another pane may have reported a reset later than this pane. Leave the
    // dead context intact and spend no attempt until the shared guard settles.
    if (gl_robust.recovering()) {
        self.device.next_attempt_ms = std.time.milliTimestamp() + gl_robust.reset_settle_poll_ms;
        return error.WaitingForDeviceReset;
    }

    const attempt = self.device.attempts;
    self.device.attempts +|= 1;
    errdefer |err| {
        const delay = gl_robust.retryDelayMs(self.device.attempts);
        self.device.next_attempt_ms = std.time.milliTimestamp() + delay;
        if (gl_robust.shouldLogAttempt(attempt)) log.warn(
            "graphics device rebuild attempt {d} failed: {}; next try in {d}ms",
            .{ attempt + 1, err, delay },
        );
    }

    if (comptime build_config.is_debug) {
        if (self.device.sim_failures_left > 0) {
            self.device.sim_failures_left -= 1;
            return error.SimulatedRebuildFailure;
        }
    }

    const surface = self.rt_surface;
    const hdc = surface.hdc orelse return error.InvalidSurface;
    const api = gl_loader.active();

    _ = api.makeCurrent(null, null);
    if (surface.hglrc) |old| {
        _ = api.deleteContext(@ptrCast(old));
        surface.hglrc = null;
    }

    // T4040: a driver fault from here on is about the context made below.
    self.device.fault_mark = driver_faults.load(.acquire);

    // On the presenter path, through the presenter's share handshake (its
    // thread lets go of its context for the moment), into its new group; the
    // link then drops everything it named in the old one. A detached link
    // means the window is going: any context will do for the rest of it.
    const created = created: {
        if (link) |l| if (l.attached()) {
            const shared = l.sharedContext(@ptrCast(hdc)) orelse
                return error.GLContextCreateFailed;
            l.rejoin(shared.gen);
            break :created shared.created;
        };
        break :created gl_robust.createContext(@ptrCast(hdc)) orelse
            return error.GLContextCreateFailed;
    };
    surface.hglrc = @ptrCast(created.hglrc);

    if (api.makeCurrent(@ptrCast(hdc), created.hglrc) == 0)
        return error.WGLMakeCurrentFailed;
    reset_status_resolved = false;

    // Same loader as threadEnter, and the same version floor: a driver swap
    // that leaves the machine on the basic display adapter answers with GDI's
    // OpenGL 1.1, which fails here and is retried until the new driver is in.
    const loader: gl_loader.GladLoadFn = gl_loader.gladLoad;
    try prepareContext(loader);

    self.device.lost = false;
    self.device.next_attempt_ms = null;
    self.device.rebuilds += 1;
    // T4040: on probation; a driver fault in its first frames discards it.
    self.device.probation_until_ms = std.time.milliTimestamp() + gl_robust.rebuild_probation_ms;
    if (sim.takeLateFault()) self.device.sim_fault_pending = true;
    log.warn(
        "graphics device rebuilt after {d} attempt(s) robust={} rebuilds={d}",
        .{ attempt + 1, created.robust, self.device.rebuilds },
    );
    if (link) |l| log.info("pane renderer rejoined the window presenter generation={d}", .{l.gen});
}

/// How often a lost pane asks whether the window presenter has rebuilt yet
/// (T2616). The presenter rebuilds as soon as it hears of the loss, so this
/// is normally one or two polls.
const pres_rebuild_poll_ms: i64 = 50;

/// Win32 frame-pacing telemetry (T40/T48): when GHOZTTY_PERF is set in
/// the environment, log frames-per-second, the longest inter-frame gap, and
/// (T1458) the cost of the present itself - `swap_max_ms` and `swap_avg_us` -
/// once per second. The gap and the swap answer different questions and only
/// the pair is diagnostic: a large `max_gap_ms` with a small `swap_avg_us` is
/// a renderer that had nothing to draw, while a `swap_avg_us` that dominates
/// the frame budget is a present that is blocking, which is what a virtual /
/// streamed display is expected to look like. Costs
/// one branch per frame when disabled. Renderer-thread only (each
/// surface has its own renderer thread; state is threadlocal so panes
/// don't interleave).
///
/// Every sample names its pane (T1147). Without that the log was a bag of
/// anonymous per-window numbers, and a grader could only reason about the
/// POPULATION: the soak's `median fps` assertion read a bimodal mix of idle
/// panes at 1 fps and loaded panes at the 60 cap, and answered a question
/// about how many panes happened to be idle. `pane=<uuid>` lets a harness
/// group by pane and grade the panes it actually loaded, and lets a reader
/// confirm from the log itself - rather than infer - that the fps=1
/// population is the idle pane.
const perf = struct {
    threadlocal var enabled: ?bool = null;
    threadlocal var window_start: ?std.time.Instant = null;
    threadlocal var last_frame: ?std.time.Instant = null;
    threadlocal var frames: u32 = 0;
    threadlocal var max_gap_ns: u64 = 0;
    threadlocal var swap_total_ns: u64 = 0;
    threadlocal var swap_max_ns: u64 = 0;

    /// A pooled renderer thread starts each pane with a fresh window (T2644).
    fn reset() void {
        window_start = null;
        last_frame = null;
        frames = 0;
        max_gap_ns = 0;
        swap_total_ns = 0;
        swap_max_ns = 0;
    }

    fn isOn() bool {
        return enabled orelse on: {
            const on = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_PERF");
            enabled = on;
            break :on on;
        };
    }

    /// A clock that only ticks when telemetry is on, so the caller can bracket
    /// a call site without paying for a timestamp on every frame in a normal
    /// build.
    fn now() ?std.time.Instant {
        if (!isOn()) return null;
        return std.time.Instant.now() catch null;
    }

    fn frame(surface: *apprt.Surface, swap_ns: u64) void {
        if (!isOn()) return;

        const tick = std.time.Instant.now() catch return;
        if (last_frame) |last| {
            const gap = tick.since(last);
            if (gap > max_gap_ns) max_gap_ns = gap;
        }
        last_frame = tick;
        frames += 1;
        swap_total_ns += swap_ns;
        if (swap_ns > swap_max_ns) swap_max_ns = swap_ns;

        const start = window_start orelse {
            window_start = tick;
            return;
        };
        const elapsed = tick.since(start);
        if (elapsed >= std.time.ns_per_s) {
            const fps = @as(u64, frames) * std.time.ns_per_s / @max(elapsed, 1);
            log.info(
                "perf pane={s} fps={d} max_gap_ms={d} swap_max_ms={d} swap_avg_us={d}",
                .{
                    surface.paneId(),
                    fps,
                    max_gap_ns / std.time.ns_per_ms,
                    swap_max_ns / std.time.ns_per_ms,
                    swap_total_ns / @max(frames, 1) / std.time.ns_per_us,
                },
            );
            window_start = tick;
            frames = 0;
            max_gap_ns = 0;
            swap_total_ns = 0;
            swap_max_ns = 0;
        }
    }
};

pub fn initShaders(
    self: *const OpenGL,
    alloc: Allocator,
    custom_shaders: []const [:0]const u8,
) !shaders.Shaders {
    _ = alloc;
    return try shaders.Shaders.init(
        self.alloc,
        custom_shaders,
    );
}

/// Get the current size of the runtime surface.
/// Has the window this frame was drawn for changed size since `surfaceSize`
/// measured it (T2418)? Read just before the swap, from the renderer thread;
/// `GetClientRect` answers for a window on another thread without a message.
fn frameOutlivedItsWindow(self: *const OpenGL, hdc: anytype) bool {
    if (comptime apprt.runtime != apprt.win32) return false;
    const hwnd = self.paneWindow(hdc) orelse return false;
    var rect: wgl.RECT = undefined;
    if (wgl.GetClientRect(hwnd, &rect) == 0) return false;
    const w = rect.right - rect.left;
    const h = rect.bottom - rect.top;
    if (w <= 0 or h <= 0) return false;
    return resize_paint.frameOutlivedItsWindow(
        self.drawn_client,
        resize_paint.packSize(@intCast(w), self.gridHeight(@intCast(h))),
    );
}

/// The window whose client the grid fills. The window the current DC belongs
/// to on the per-pane path; on the window presenter path the context is
/// current on a hidden helper (T2615), so it is the surface's own pane window.
fn paneWindow(self: *const OpenGL, hdc: anytype) ?std.os.windows.HWND {
    if (comptime apprt.runtime != apprt.win32) return null;
    if (self.rt_surface.present_link != null or self.rt_surface.gl_helper != null) {
        const h = self.rt_surface.hwnd orelse return null;
        return @ptrCast(h);
    }
    return wgl.WindowFromDC(hdc);
}

/// The part of a client area `client_h` px tall that the grid draws into:
/// all of it, less the banner band a window on the composition path spans
/// (T2566). The band is the window's top, so the GL viewport - whose origin
/// is the bottom-left - lands the grid below it on either present path.
fn gridHeight(self: *const OpenGL, client_h: u32) u32 {
    if (comptime apprt.runtime != apprt.win32) return client_h;
    return resize_paint.gridHeight(client_h, self.rt_surface.gridBand());
}

pub fn surfaceSize(self: *OpenGL) !struct { width: u32, height: u32 } {
    if (comptime apprt.runtime == apprt.win32) self.drawn_client = 0;

    // On Win32, query the actual window client rect instead of
    // GL_VIEWPORT. GL_VIEWPORT is only updated when we call
    // glViewport explicitly (no framework does it for us), creating
    // a chicken-and-egg problem during resize. The Win32 Surface
    // caches the client dimensions from WM_SIZE.
    if (comptime apprt.runtime == apprt.win32) {
        // Use the thread-local WGL DC to find our HWND, then query
        // the actual window client rect for the current size.
        const hdc = gl_loader.active().getCurrentDC() orelse return error.NoCurrentContext;
        const hwnd = self.paneWindow(hdc) orelse return error.NoWindow;
        var rect: wgl.RECT = undefined;
        if (wgl.GetClientRect(hwnd, &rect) != 0) {
            const w: u32 = @intCast(rect.right - rect.left);
            const client_h: u32 = @intCast(rect.bottom - rect.top);
            const h = if (client_h > 0) self.gridHeight(client_h) else 0;
            if (w > 0 and h > 0) {
                // Update glViewport to match
                gl.glad.context.Viewport.?(0, 0, @intCast(w), @intCast(h));
                self.drawn_client = resize_paint.packSize(w, h);
                // T2974: grow-only storage trims once the size holds still.
                const now = std.time.Instant.now() catch null;
                self.storage.note(w, h, now);
                // T3096: only noted here; the frame spends a try once it
                // knows it redraws (`storageTrimResolve`).
                self.storage_trim_now = false;
                self.storage_trim_due = storage_trim.enabled() and self.storage.due(now);
                self.resize_first_frame = self.resize_prev_client != 0 and
                    self.resize_prev_client != self.drawn_client;
                self.resize_prev_client = self.drawn_client;
                // T2485 D22: the first swap after a resize can land
                // in a back buffer still at the old size - the old width's
                // picture with black beyond it, for one frame. Re-making the
                // context current asks the driver to revalidate the drawable.
                // Not on the composition path, which never presents through
                // that drawable, and where the rebind was a third of a resize
                // step's first frame (T2577).
                if (self.resize_first_frame and self.comp == null and
                    (resizeFix() == .rebind or resizeFix() == .verify))
                {
                    const api = gl_loader.active();
                    _ = api.makeCurrent(hdc, api.getCurrentContext());
                }
                return .{ .width = w, .height = h };
            }
        }
    }

    var viewport: [4]gl.c.GLint = undefined;
    gl.glad.context.GetIntegerv.?(gl.c.GL_VIEWPORT, &viewport);
    return .{
        .width = @intCast(viewport[2]),
        .height = @intCast(viewport[3]),
    };
}

/// Initialize a new render target which can be presented by this API.
pub fn initTarget(self: *const OpenGL, width: usize, height: usize) !Target {
    return Target.init(.{
        .internal_format = if (self.blending.isLinear()) .srgba else .rgba,
        .width = width,
        .height = height,
        // Win32 keeps the target across a window-edge drag's sizes (T2577).
        .grow_only = apprt.runtime == apprt.win32,
    });
}

/// The frame in progress should rebuild `target` rather than keep its
/// storage (T2974): the size has settled and the target still holds what a
/// larger size grew it to. `generic.zig` asks before `resizeInPlace`.
pub fn storageTrimDue(self: *const OpenGL, target: *const Target) bool {
    return self.storage_trim_now and target.oversized();
}

/// The frame in progress decided whether it redraws (T3096). A trim
/// `surfaceSize` found due is taken only by a frame that redraws; a frame that
/// only re-presents the last target (synchronized output, a held prompt
/// redraw) rebuilds nothing, so it spends no try and leaves the trim for the
/// next redraw. `generic.zig` calls this before its redraw-or-repeat branch.
pub fn storageTrimResolve(self: *OpenGL, redraws: bool) void {
    if (comptime apprt.runtime != apprt.win32) return;
    const due = self.storage_trim_due;
    self.storage_trim_due = false;
    self.storage_trim_now = self.storage.resolve(due, redraws);
}

/// The frame in progress is a trim frame (T2974/T3098): the generic renderer
/// reallocates oversized cell buffers before it syncs them.
pub fn storageTrimNow(self: *const OpenGL) bool {
    return self.storage_trim_now;
}

/// Whether the frame in progress left a cell buffer oversized (T3098); read
/// by `noteStorage` when the frame presents.
pub fn noteCellStorage(self: *OpenGL, oversized: bool) void {
    if (comptime apprt.runtime != apprt.win32) return;
    self.cells_oversized = oversized;
}

/// Milliseconds until this pane should draw once more to give back storage a
/// larger size left behind, or null when nothing is owed (T2974). The
/// renderer thread arms a timer on it after every frame.
pub fn storageTrimInMs(self: *const OpenGL) ?u64 {
    if (!storage_trim.enabled()) return null;
    return self.storage.dueInMs(std.time.Instant.now() catch null);
}

/// Record whether the frame just presented left any grow-only storage bigger
/// than `target`'s size needs (T2974).
fn noteStorage(self: *OpenGL, target: Target) void {
    if (comptime apprt.runtime != apprt.win32) return;
    self.storage_trim_now = false;
    const w: u32 = @intCast(target.width);
    const h: u32 = @intCast(target.height);
    var over = target.oversized() or self.cells_oversized;
    if (self.comp) |p| over = over or p.oversized(w, h);
    for (self.pres_cap) |cap| {
        if (cap[0] == 0) continue;
        over = over or storage_trim.oversized2(cap[0], cap[1], w, h, Target.grow_bucket);
    }
    self.storage.oversized = over;
}

/// Present the provided target.
pub fn present(self: *OpenGL, target: Target) !void {
    defer self.noteStorage(target);
    // In order to present a target we blit it to the default framebuffer.

    // We disable GL_FRAMEBUFFER_SRGB while doing this blit, otherwise the
    // values may be linearized as they're copied, but even though the draw
    // framebuffer has a linear internal format, the values in it should be
    // sRGB, not linear!
    try gl.disable(gl.c.GL_FRAMEBUFFER_SRGB);
    defer gl.enable(gl.c.GL_FRAMEBUFFER_SRGB) catch |err| {
        log.err("Error re-enabling GL_FRAMEBUFFER_SRGB, err={}", .{err});
    };

    // Update the viewport to match the target dimensions. On Win32
    // there's no framework (like GTK's GLArea) that automatically
    // updates glViewport when the window resizes.
    gl.glad.context.Viewport.?(0, 0, @intCast(target.width), @intCast(target.height));

    // On the window presenter path (T2615) the frame goes into a slot
    // texture the presenter composes from.
    if (comptime apprt.runtime == apprt.win32) {
        if (self.rt_surface.present_link) |l| return self.presToSlot(l, target);
    }

    // On the composition path (T2466) the frame goes into the swap chain's
    // shared texture instead of the window's default framebuffer.
    self.traceStage("comp-begin");
    const comp_fbo: ?gl.Framebuffer = if (comptime apprt.runtime == apprt.win32)
        self.compBegin(target.width, target.height)
    else
        null;
    self.traceStage("comp-begun");
    const comp_bind = if (comp_fbo) |f| try f.bind(.draw) else null;
    defer if (comp_bind) |b| b.unbind();
    // Set once the blit below is issued (T2977).
    self.comp_wrote_target = false;

    // The lab's planted one-frame background flash (T2383). The whole window,
    // not just the target's extent: `glClear` ignores the viewport. The target
    // is still recorded below, so a `presentLastTarget` shows the real frame.
    if (self.lab_erase_next) {
        self.lab_erase_next = false;
        const m = @import("../apprt/win32/lab_plant.zig").magenta;
        gl.clearColor(m[0], m[1], m[2], 1.0);
        gl.clear(gl.c.GL_COLOR_BUFFER_BIT);
        self.last_target = target;
        return;
    }

    // Bind the target for reading.
    const fbobind = try target.framebuffer.bind(.read);
    defer fbobind.unbind();

    // Blit. A D3D texture's origin is its top-left, so the composition path
    // writes the rows bottom-up (T2466).
    const w: u32 = @intCast(target.width);
    const h: u32 = @intCast(target.height);
    const b: gl_comp_present.Blit = if (comp_fbo != null)
        gl_comp_present.flipBlit(w, h)
    else
        .{ .src = .{ 0, 0, @intCast(w), @intCast(h) }, .dst = .{ 0, 0, @intCast(w), @intCast(h) } };
    gl.glad.context.BlitFramebuffer.?(
        b.src[0],
        b.src[1],
        b.src[2],
        b.src[3],
        b.dst[0],
        b.dst[1],
        b.dst[2],
        b.dst[3],
        gl.c.GL_COLOR_BUFFER_BIT,
        gl.c.GL_NEAREST,
    );
    self.comp_wrote_target = comp_fbo != null;

    // T2515: a premultiplied chain under a window toggled opaque shows its
    // frame solid, the way the WGL pane's window stops honouring alpha then:
    // only the alpha channel is cleared, to 1.
    if (comptime apprt.runtime == apprt.win32) if (self.comp) |p| if (comp_fbo != null and
        gl_comp_present.forceOpaqueAlpha(p.premultiplied, self.rt_surface.windowTranslucent()))
    {
        const ctx = gl.glad.context;
        ctx.ColorMask.?(gl.c.GL_FALSE, gl.c.GL_FALSE, gl.c.GL_FALSE, gl.c.GL_TRUE);
        ctx.ClearColor.?(0, 0, 0, 1);
        ctx.Clear.?(gl.c.GL_COLOR_BUFFER_BIT);
        ctx.ColorMask.?(gl.c.GL_TRUE, gl.c.GL_TRUE, gl.c.GL_TRUE, gl.c.GL_TRUE);
    };

    // Keep track of this target in case we need to repeat it.
    self.last_target = target;
}

/// Decide this context's present path on its first frame, and on the
/// composition path lock the shared texture for this frame (T2466). Null
/// means: blit into the window's default framebuffer, as before.
fn compBegin(self: *OpenGL, width: usize, height: usize) ?gl.Framebuffer {
    // T3739: a stranded pane (see `compLeaveHelper`) tries again when due.
    const retry_due = self.comp == null and self.comp_retry_at_ms != 0 and
        std.time.milliTimestamp() >= self.comp_retry_at_ms;
    if (!self.comp_tried or retry_due) {
        self.comp_tried = true;
        self.comp_retry_at_ms = 0;
        if (retry_due) log.info("retrying the composition path for a pane that could not draw (attempt {})", .{self.comp_retries});
        if (gl_comp_present.enabled()) self.compInit(width, height);
    }
    // T2515: a chain's alpha mode is fixed when it is made, so an opaque one
    // under a window that has since turned translucent is made again.
    if (self.comp) |old| if (gl_comp_present.needsAlphaRebuild(old.premultiplied, self.rt_surface.windowTranslucent())) {
        compRetract(self);
        old.deinit();
        self.alloc.destroy(old);
        self.comp = null;
        log.info("composition swap chain rebuilt: the window turned translucent", .{});
        self.compInit(width, height);
    };
    const p = self.comp orelse return null;
    // The swap chain holds the grid; its visual sits below the banner band
    // the window spans (T2566).
    p.setBand(self.rt_surface.gridBand()) catch |err| {
        self.compFail(err);
        return null;
    };
    // The window could not carry the pane's visual (T2553): fall back to
    // SwapBuffers, the same as any other composition failure.
    if (p.surface_handle != null and self.rt_surface.comp_tree_slot.refused.load(.acquire)) {
        self.compFail(error.TreeRefused);
        return null;
    }
    return p.begin(@intCast(width), @intCast(height), self.storage_trim_now) catch |err| {
        self.compFail(err);
        return null;
    };
}

fn compInit(self: *OpenGL, width: usize, height: usize) void {
    const hwnd = self.rt_surface.hwnd orelse return;
    const p = self.alloc.create(gl_comp_present.Presenter) catch return;
    // T2553: into the window's tree only when the window says it can host
    // the visual; a handle nobody adopts is a pane that never shows.
    const tree_wanted = gl_comp_present.treeEnabled();
    const in_tree = tree_wanted and
        self.rt_surface.comp_tree_slot.host_ready.load(.acquire);
    // T2945: the knob used to drop silently when the window had no chrome
    // host (GHOZTTY_COMP_CHROME off), and a whole A/B was run on the wrong
    // path before anyone read `tree=false`. Say why it did not engage.
    // Since T4015 the tree is the default, so only an explicit knob earns it.
    if (tree_wanted and !in_tree and gl_comp_present.treeExplicitlyOn()) log.warn(
        "GHOZTTY_COMP_PANE_TREE is set but this window has no compositor chrome host (GHOZTTY_COMP_CHROME off?); the pane presents on its own child window",
        .{},
    );
    // T2515: composed by alpha in a translucent window, as the WGL pane is.
    const premultiplied = self.rt_surface.windowTranslucent();
    gl_trace.begin(self.traceId(), .chain);
    defer gl_trace.end(self.traceId(), .chain);
    p.* = gl_comp_present.Presenter.init(hwnd, @intCast(width), @intCast(height), in_tree, premultiplied) catch |err| {
        self.alloc.destroy(p);
        const f = gl_comp_present.Presenter.lastFailure();
        log.warn(
            "composition present unavailable ({}) at {s} hr=0x{x}; this pane presents with SwapBuffers",
            .{ err, f.stage, @as(u32, @bitCast(f.hr)) },
        );
        compLeaveHelper(self);
        return;
    };
    p.hwnd = hwnd;
    self.comp = p;
    log.info("pane presents through a composition swap chain warp={} tree={} premultiplied={} shared={} waitable={}", .{ p.warp, in_tree, premultiplied, p.shared_device, p.latency_wait != null });
    if (p.surface_handle) |h| {
        self.rt_surface.comp_tree_slot.publish(h);
        comp_overlay.notify(hwnd);
        log.info("pane surface handle published to the window tree", .{});
    }
    // Hand the tree to the window thread for its overlay visuals (T2467).
    if (p.overlayTree()) |tree| {
        self.rt_surface.comp_overlay_slot.publish(tree, comp_overlay.RefOps.com);
        comp_overlay.notify(hwnd);
        log.info("pane overlay tree published", .{});
    }
}

/// Take the presenter's tree back from the window thread before it goes; the
/// window thread re-syncs its overlays (to popups) on the posted message.
fn compRetract(self: *const OpenGL) void {
    // Both trees, and both before the presenter goes: once the tree slot's
    // retract returns, no window-thread adopt is using the surface handle.
    const tree = self.rt_surface.comp_tree_slot.retract();
    const overlay = self.rt_surface.comp_overlay_slot.retract(comp_overlay.RefOps.com);
    if (!tree and !overlay) return;
    if (self.rt_surface.hwnd) |hwnd| comp_overlay.notify(hwnd);
}

/// A frame on the composition path failed: drop to SwapBuffers for the life
/// of this context, and take the visual off the window so its own content
/// shows again.
fn compFail(self: *OpenGL, err: anyerror) void {
    const p = self.comp orelse return;
    const f = gl_comp_present.Presenter.lastFailure();
    log.warn(
        "composition present failed ({}) at {s} hr=0x{x}; falling back to SwapBuffers",
        .{ err, f.stage, @as(u32, @bitCast(f.hr)) },
    );
    compRetract(self);
    p.deinit();
    self.alloc.destroy(p);
    self.comp = null;
    compLeaveHelper(self);
}

/// T2788: a composition pane's context lives on a hidden helper; SwapBuffers
/// needs it on the pane's own window.
fn compLeaveHelper(self: *OpenGL) void {
    if (comptime apprt.runtime != apprt.win32) return;
    if (self.rt_surface.adoptPaneDrawable()) return;
    // T3739: the context is still on the helper, so nothing this pane draws
    // reaches the screen. Try the composition path again rather than stay
    // blank; `adoptPaneDrawable` has logged why the move failed.
    if (gl_comp_present.strandedRetryDelay(self.comp_retries)) |ms| {
        self.comp_retries += 1;
        self.comp_retry_at_ms = std.time.milliTimestamp() + ms;
        log.warn("could not move the pane context onto its window; retrying the composition path in {}ms (attempt {} of {})", .{ ms, self.comp_retries, gl_comp_present.stranded_retry_ms.len });
    } else {
        log.warn("could not move the pane context onto its window; this pane may not show (composition retries exhausted)", .{});
    }
}

/// May the renderer free this pane's targets now that it is hidden (T2474)?
/// Only on Win32, and only when the WINDOW is hidden (minimized, cloaked,
/// covered, parked by a close-undo) or the pane's tab went behind another
/// (T2975), or a zoom is drawn over it or it is stashed (T3104): see
/// `Surface.window_hidden`. A stack card whose strip face carries its frame
/// keeps its target. Never while the device is lost - the targets are dead
/// with it and the rebuild owns them.
///
/// GTK (T3645): the apprt says hidden only when the pane cannot be seen
/// (`Surface.syncSeen`: a background tab, a pane behind a stacked strip, a
/// minimized or suspended window). What GTK shows is the GtkGLArea's own
/// texture, which the frames' targets only blit into, so no picture goes
/// with them; the release runs on the main thread (`queueAppThreadRelease`).
pub fn releaseHiddenTargetsNow(self: *const OpenGL) bool {
    if (comptime apprt.runtime == apprt.gtk) return !self.device.lost;
    if (comptime apprt.runtime != apprt.win32) return false;
    if (self.device.lost) return false;
    if (comptime apprt.runtime == apprt.win32) {
        if (gl_robust.recovering()) return false;
    }
    return self.rt_surface.windowHidden();
}

/// May the renderer free this pane's targets and atlas copies now that it has
/// drawn nothing for `idle_release_ns` (T3103, Mac 8b0de569b)? Win32 only,
/// never while the device is lost, and not under `GHOZTTY_IDLE_FRAME_RELEASE=0`
/// (the harnesses that measure the hidden release alone, and a way back if
/// a driver ever shows the release on screen). Nothing is presented by the
/// release, so the window keeps showing the last frame; the next frame draws
/// in full (`hiddenTargetsReleased` forgot the target a re-present would use).
///
/// GTK too (T3645), on the same terms: the GtkGLArea keeps showing its own
/// texture until the next render, which draws in full on GTK anyway.
pub fn releaseIdleTargetsNow(self: *const OpenGL) bool {
    if (comptime apprt.runtime != apprt.win32 and apprt.runtime != apprt.gtk) return false;
    if (self.device.lost) return false;
    if (comptime apprt.runtime == apprt.win32) {
        if (gl_robust.recovering()) return false;
    }
    return idleReleaseEnabled();
}

/// GTK (T3645): the release frees GL names, and only the main thread has a
/// GL context there (frames are drawn through the pane's GtkGLArea; see
/// `threadEnter`). So the render thread asks the apprt to run
/// `Renderer.releaseQueuedFrames` on the main thread with the area's context
/// current, and does nothing itself. True when it was handed over.
pub fn queueAppThreadRelease(self: *const OpenGL) bool {
    if (comptime apprt.runtime != apprt.gtk) return false;
    self.rt_surface.queueFrameRelease();
    return true;
}

pub const idle_release_knob = "GHOZTTY_IDLE_FRAME_RELEASE";
pub const hidden_swap_shrink_knob = "GHOZTTY_HIDDEN_SWAP_SHRINK";

/// Read once per process: a hidden pane's swap chain shrinks (T3091) unless
/// the knob says off - the same off values as the idle release's.
fn hiddenSwapShrinkEnabled() bool {
    const S = struct {
        var once = std.once(read);
        var on: bool = true;
        fn read() void {
            const raw = std.process.getEnvVarOwned(std.heap.page_allocator, hidden_swap_shrink_knob) catch return;
            defer std.heap.page_allocator.free(raw);
            on = idleReleaseKnobOn(raw);
        }
    };
    S.once.call();
    return S.on;
}

/// Read once per process: on unless the knob says off.
fn idleReleaseEnabled() bool {
    const S = struct {
        var once = std.once(read);
        var on: bool = true;
        fn read() void {
            const raw = std.process.getEnvVarOwned(std.heap.page_allocator, idle_release_knob) catch return;
            defer std.heap.page_allocator.free(raw);
            on = idleReleaseKnobOn(raw);
        }
    };
    S.once.call();
    return S.on;
}

/// The knob's value: off only for an explicit "0", "false" or "off".
pub fn idleReleaseKnobOn(raw: []const u8) bool {
    const v = std.mem.trim(u8, raw, " \t\r\n");
    return !(std.mem.eql(u8, v, "0") or
        std.ascii.eqlIgnoreCase(v, "false") or
        std.ascii.eqlIgnoreCase(v, "off"));
}

test "idleReleaseKnobOn: only an explicit off turns the idle release off" {
    const testing = std.testing;
    try testing.expect(idleReleaseKnobOn(""));
    try testing.expect(idleReleaseKnobOn("1"));
    try testing.expect(idleReleaseKnobOn("on"));
    try testing.expect(!idleReleaseKnobOn("0"));
    try testing.expect(!idleReleaseKnobOn(" off "));
    try testing.expect(!idleReleaseKnobOn("FALSE"));
}

/// GTK (T3775): after a release, point this context's driver state away from
/// the storage just freed, so the driver can let it go now rather than at the
/// pane's next frame. Deleting a GL name does not drop the references the
/// driver's bound state holds: Mesa updates its framebuffer and fragment
/// sampler bindings only when a draw validates them, so after the last frame
/// the context can still name the old target (the pipe framebuffer from the
/// cell draw; llvmpipe's setup keeps the present blit's source), and a pane
/// that has gone idle does not draw again. Measured on Mesa 25.2.8 llvmpipe
/// 2026-11-28 with an allocation trace: without this draw an idle release
/// left the target's storage allocated until the pane's next frame, and with
/// it the storage is freed inside the release (test/linux/frame-release.sh
/// R5). A `glClear` validates only the framebuffer and was not enough.
///
/// The fix is one draw: the `bg_color` pipeline (no samplers, no vertex
/// buffers) draws one triangle into the new 1x1 `target`. That rebinds the
/// framebuffer to the 1x1 and unbinds every fragment sampler view. What it
/// draws does not matter: the 1x1 target is never shown, and the next frame
/// rebuilds it and draws in full. `hiddenTargetsReleased`'s `glFinish` then
/// retires the draw, so the old storage is freed before the release returns.
pub fn dropReleasedFrameRefs(self: *const OpenGL, target: Target, pipeline: Pipeline) void {
    _ = self;
    if (comptime apprt.runtime != apprt.gtk) return;
    const fbobind = target.framebuffer.bind(.framebuffer) catch return;
    defer fbobind.unbind();
    const pbind = pipeline.program.use() catch return;
    defer pbind.unbind();
    const vaobind = pipeline.vao.bind() catch return;
    defer vaobind.unbind();
    // The frame draw relies on the viewport it already has, so put it back.
    const ctx = gl.glad.context;
    var vp: [4]gl.c.GLint = undefined;
    ctx.GetIntegerv.?(gl.c.GL_VIEWPORT, &vp);
    defer ctx.Viewport.?(vp[0], vp[1], vp[2], vp[3]);
    ctx.Viewport.?(0, 0, 1, 1);
    gl.drawArrays(gl.c.GL_TRIANGLES, 0, 3) catch |err| {
        log.warn("frame release: could not draw to drop the released frames' references err={}", .{err});
    };
}

/// The renderer freed the targets (`releaseFrameResources`): the one recorded
/// here is gone, so nothing may present or capture it again. The next frame
/// draws in full and records a new one.
pub fn hiddenTargetsReleased(self: *OpenGL, hidden: bool) void {
    self.last_target = null;
    if (comptime apprt.runtime == apprt.win32) gl_trace.begin(self.traceId(), .release);
    defer if (comptime apprt.runtime == apprt.win32) gl_trace.end(self.traceId(), .release);
    // T2975: the composition path's GL->D3D staging texture is window-sized
    // too, and nothing reads it between frames. `begin` rebuilds the texture
    // on the first frame back.
    if (self.comp) |p| {
        p.releaseShared();
        // T3091: and the swap chain's own window-sized buffers. DWM keeps the
        // last Present on screen across the shrink, so a reveal still shows
        // the old frame until the redraw lands; `begin` grows the chain back.
        // Hidden only: an idle pane is on screen. And not a minimized
        // window's panes, whose picture the taskbar preview still shows.
        // `GHOZTTY_HIDDEN_SWAP_SHRINK=0` keeps them (the A/B of
        // test\win32\hidden-window-memory.ps1 section T).
        if (comptime apprt.runtime == apprt.win32) {
            if (hidden and hiddenSwapShrinkEnabled() and !self.rt_surface.windowMinimized()) p.shrinkSwap();
        }
    }
    // T3092: the window presenter path's counterpart. Its two slot textures
    // are pane-sized too; a pane the presenter is not composing gives up the
    // one its reveal would not show. Same knob as the swap shrink.
    if (comptime apprt.runtime == apprt.win32) {
        if (hidden and hiddenSwapShrinkEnabled()) {
            if (self.rt_surface.present_link) |l| self.presDropSpare(l);
        }
    }
    // The deletes sit in the command stream until something submits it, and
    // a hidden pane draws nothing that would: without this the driver keeps
    // the storage until the window is shown again.
    gl.finish();
}

/// Present the last presented target again.
pub fn presentLastTarget(self: *OpenGL) !void {
    // The window presenter keeps holding the last frame it took, so a repeat
    // would be a copy of what it already has (T2615). A planted lab frame
    // still goes through.
    if (comptime apprt.runtime == apprt.win32) {
        if (self.rt_surface.present_link != null and self.pres_has_frame and !self.lab_erase_next) return;
        // T2977: the same on the composition path. Its flip-model chain keeps
        // its last Present on screen, so a repeat was a full-frame blit, a
        // full-frame copy and a Present of pixels already there. Only the WGL
        // path, whose SwapBuffers leaves an undefined back buffer, needs it.
        // The debug log is the oracle of test\win32\comp-repeat-present.ps1.
        if (self.comp) |p| if (self.last_target != null) {
            if (repeatIsNoop(p.shows_last_target, self.lab_erase_next) and !gl_comp_present.debugRepeatPresent()) {
                log.debug("comp repeat present skipped: the chain already shows the frame", .{});
                return;
            }
            log.debug("comp repeat presented", .{});
        };
    }
    if (self.last_target) |target| try self.present(target);
}

/// Whether presenting the last target again would change nothing on screen
/// (T2977): the composition chain already shows it, and no planted lab frame
/// is due (that one must go through, `lab_plant.zig`).
fn repeatIsNoop(shows_last_target: bool, lab_erase_next: bool) bool {
    return shows_last_target and !lab_erase_next;
}

test "a repeat of the composition chain's own last frame is skipped, nothing else is (T2977)" {
    try std.testing.expect(repeatIsNoop(true, false));
    // A frame written and then dropped (the layout outran it), a new chain,
    // and a planted lab frame all still present.
    try std.testing.expect(!repeatIsNoop(false, false));
    try std.testing.expect(!repeatIsNoop(true, true));
    try std.testing.expect(!repeatIsNoop(false, true));
}

// -------------------------------------------------------------------------
// The window presenter path (T2610 step 3c, T2615). The presenter half, and
// the why, are `apprt/win32/WindowPresenter.zig`; the slot rules are
// `gl_window_presenter.SlotPair`.
// -------------------------------------------------------------------------

/// How long `presAcquire` waits, per try, for the presenter to take the
/// frame already published. Two tries, a little over two vblanks at 60 Hz:
/// the presenter takes a composed pane's frame at its next compose. A pane it
/// is not composing (hidden behind a tab, folded in a stack) never waits here
/// at all (T2622): it reclaims its untaken slot instead.
const pres_wait_ms: u32 = 20;

/// The slot this frame may be drawn into, after the GPU is past every
/// compose that read it. Null drops the frame: the presenter has not taken
/// the last one in time, or is gone (the window is being destroyed).
fn presAcquire(self: *OpenGL, l: anytype) ?u1 {
    // The presenter has left this context's group (T2616) and will not take
    // from this link until it rejoins: do not wait for it. `checkDevice` at
    // the end of this frame starts the rebuild.
    if (l.stale()) return null;
    var tries: u8 = 0;
    while (true) {
        if (l.slots.acquire()) |slot| {
            const rel = l.takeRelease(slot);
            if (rel != 0) {
                const sync: gl.c.GLsync = @ptrFromInt(rel);
                gl.glad.context.WaitSync.?(sync, 0, gl.c.GL_TIMEOUT_IGNORED);
                gl.glad.context.DeleteSync.?(sync);
            }
            return slot;
        }
        // T2622: nothing is going to take the frame waiting in the pending
        // slot, so draw this one over it rather than wait 2x20ms and drop it.
        // Whatever the pane shows when it is composed again is then its
        // newest frame, not one from before it was hidden. The presenter
        // never read that slot (a pending slot is not the held one), and its
        // release fence, if any, was consumed when the renderer acquired it.
        if (!l.composed.load(.seq_cst)) {
            if (l.slots.reclaim()) |slot| {
                self.presCount(&self.pres_reclaims, "redrew its untaken frame in place: the window presenter is not composing this pane");
                return slot;
            }
            // Taken meanwhile: the ordinary path answers now.
            continue;
        }
        if (!l.attached() or tries == 2) {
            if (l.attached()) self.presCount(&self.pres_drops, "dropped a frame: the window presenter did not take the last one in time");
            return null;
        }
        _ = wgl.WaitForSingleObject(@ptrCast(l.signal), pres_wait_ms);
        tries += 1;
    }
}

/// Count one `presAcquire` outcome and log it on the 1st, 2nd, 4th, 8th...
/// occurrence, with both totals, so the log says it happened and roughly how
/// often without a line per frame.
fn presCount(self: *OpenGL, counter: *u64, what: []const u8) void {
    counter.* += 1;
    if (!std.math.isPowerOfTwo(counter.*)) return;
    log.info("pane renderer {s} reclaims={d} drops={d}", .{ what, self.pres_reclaims, self.pres_drops });
}

fn presToSlot(self: *OpenGL, l: anytype, target: Target) !void {
    self.last_target = target;
    // A dropped frame is counted (and logged) by `presAcquire`; a planted
    // lab frame waits for the next frame that has a slot.
    const slot = self.presAcquire(l) orelse return;
    const w: u32 = @intCast(target.width);
    const h: u32 = @intCast(target.height);
    const c = &gl.glad.context;

    // The slot texture, created on first use and grown like the target.
    if (l.tex[slot] == 0) {
        var name: gl.c.GLuint = 0;
        c.GenTextures.?(1, &name);
        l.tex[slot] = name;
        self.pres_cap[slot] = .{ 0, 0 };
    }
    // T2974: a settled size also rebuilds a slot a larger size grew.
    const trim_slot = self.storage_trim_now and
        storage_trim.oversized2(self.pres_cap[slot][0], self.pres_cap[slot][1], w, h, Target.grow_bucket);
    if (self.pres_cap[slot][0] < w or self.pres_cap[slot][1] < h or trim_slot) {
        const cw: u32 = @intCast(Target.capacityFor(w, true));
        const ch: u32 = @intCast(Target.capacityFor(h, true));
        c.BindTexture.?(gl.c.GL_TEXTURE_2D, l.tex[slot]);
        c.TexParameteri.?(gl.c.GL_TEXTURE_2D, gl.c.GL_TEXTURE_MIN_FILTER, gl.c.GL_NEAREST);
        c.TexParameteri.?(gl.c.GL_TEXTURE_2D, gl.c.GL_TEXTURE_MAG_FILTER, gl.c.GL_NEAREST);
        c.TexImage2D.?(gl.c.GL_TEXTURE_2D, 0, gl.c.GL_RGBA8, @intCast(cw), @intCast(ch), 0, gl.c.GL_RGBA, gl.c.GL_UNSIGNED_BYTE, null);
        c.BindTexture.?(gl.c.GL_TEXTURE_2D, 0);
        self.pres_cap[slot] = .{ cw, ch };
    }

    if (self.pres_fbo == null) self.pres_fbo = try gl.Framebuffer.create();
    const draw = try self.pres_fbo.?.bind(.draw);
    defer draw.unbind();
    c.FramebufferTexture2D.?(gl.c.GL_DRAW_FRAMEBUFFER, gl.c.GL_COLOR_ATTACHMENT0, gl.c.GL_TEXTURE_2D, l.tex[slot], 0);

    if (self.lab_erase_next) {
        // The lab's planted one-frame flash (T2383), into the slot.
        self.lab_erase_next = false;
        const m = @import("../apprt/win32/lab_plant.zig").magenta;
        gl.clearColor(m[0], m[1], m[2], 1.0);
        gl.clear(gl.c.GL_COLOR_BUFFER_BIT);
    } else {
        const read = try target.framebuffer.bind(.read);
        defer read.unbind();
        c.BlitFramebuffer.?(0, 0, @intCast(w), @intCast(h), 0, 0, @intCast(w), @intCast(h), gl.c.GL_COLOR_BUFFER_BIT, gl.c.GL_NEAREST);
    }
    self.pres_slot = slot;
    self.pres_w = w;
    self.pres_h = h;
}

/// The swap site's replacement: fence the slot `present` drew, flush so the
/// presenter's context can see the fence, publish, and ask for a compose.
fn presPublish(self: *OpenGL, l: anytype) void {
    const slot = self.pres_slot orelse {
        self.rt_surface.tracePresent(self.drawn_client, false);
        return;
    };
    self.pres_slot = null;
    const c = &gl.glad.context;
    const fence = c.FenceSync.?(gl.c.GL_SYNC_GPU_COMMANDS_COMPLETE, 0);
    c.Flush.?();
    self.pres_frame_id += 1;
    const replaced = l.slots.publish(slot, .{
        .fence = @intFromPtr(fence),
        .frame_id = self.pres_frame_id,
        .width = self.pres_w,
        .height = self.pres_h,
    });
    if (replaced) |old| if (old != 0) c.DeleteSync.?(@ptrFromInt(old));
    self.pres_has_frame = true;
    // The renderer is running: from here a presenter rebuild may wake it.
    l.armed.store(true, .release);
    // T2622: a pane the presenter is not composing asks for no compose: it
    // would swap the window for a frame nobody takes. Read after the publish,
    // so a layout pass that composes it from now on has its compose come
    // after this frame was published (`PaneLink.composed`).
    if (l.composed.load(.seq_cst)) _ = l.notify();
    self.rt_surface.tracePresent(self.drawn_client, true);
    if (self.pres_frame_id == 1) log.info("pane renderer published its first frame to the window presenter", .{});
}

/// Renderer thread, woken while hidden (`Thread.wakeupCallback`): the hidden
/// release found the pane still composed - it runs as the pane is hidden,
/// usually before the layout pass syncs the presenter - and the presenter's
/// sync has since marked it uncomposed and woken this thread (T3092).
pub fn hiddenWake(self: *OpenGL) void {
    if (comptime apprt.runtime != apprt.win32) return;
    const l = self.rt_surface.present_link orelse return;
    if (!l.drop_owed.load(.acquire)) return;
    if (self.device.lost) return;
    self.presDropSpare(l);
    gl.finish();
}

/// Renderer thread, after a hidden release (T3092): free the slot texture a
/// reveal would not show (`PaneLink.dropSpareSlots`). Not between a frame's
/// `present` and its publish: the slot drawn is owed to the presenter.
fn presDropSpare(self: *OpenGL, l: anytype) void {
    if (self.pres_slot != null) return;
    const left = l.dropSpareSlots() orelse return;
    const c = &gl.glad.context;
    for (left.fences) |f| if (f != 0) c.DeleteSync.?(@ptrFromInt(f));
    // The slot FBO still names the last slot drawn, and a delete detaches a
    // texture only from the BOUND framebuffer: left attached, its storage
    // would live on. `presToSlot` attaches a slot again every frame.
    if (self.pres_fbo) |fbo| {
        if (fbo.bind(.draw)) |draw| {
            defer draw.unbind();
            c.FramebufferTexture2D.?(gl.c.GL_DRAW_FRAMEBUFFER, gl.c.GL_COLOR_ATTACHMENT0, gl.c.GL_TEXTURE_2D, 0, 0);
        } else |_| {}
    }
    var freed: u32 = 0;
    for (left.tex, 0..) |t, i| {
        if (t == 0) continue;
        var name: gl.c.GLuint = t;
        c.DeleteTextures.?(1, &name);
        self.pres_cap[i] = .{ 0, 0 };
        freed += 1;
    }
    if (freed > 0) log.debug("hidden pane's spare presenter slot freed slots={d}", .{freed});
}

/// Renderer thread, as it exits, with the context current: take the pane off
/// the presenter, then delete what only this side can.
fn presRetire(self: *const OpenGL, l: anytype) void {
    const left = l.unlink();
    const c = &gl.glad.context;
    for (left.fences) |f| if (f != 0) c.DeleteSync.?(@ptrFromInt(f));
    if (self.pres_fbo) |f| f.destroy();
    for (left.tex) |t| if (t != 0) {
        var name: gl.c.GLuint = t;
        c.DeleteTextures.?(1, &name);
    };
}

/// Start capturing the last presented render target, downscaled to (w, h),
/// as bottom-up BGRA pixels. Renderer thread, win32 hero-mode thumbnails
/// (T59a). Reads from the OFFSCREEN target texture — not the window back
/// buffer — so it stays valid for panes whose HWND is hidden (no DWM
/// redirection / pixel-ownership involved).
///
/// Asynchronous since T2930: the pixels are read into a pixel-pack buffer
/// behind a fence and taken by `captureThumbFinish` once the GPU has them.
/// `glReadPixels` into client memory waited for the GPU to drain the frame
/// just drawn - 1-1.6 ms, up to 8 ms - and the pane's next frame waited
/// behind it. A capture already in flight is replaced.
pub fn captureThumbStart(self: *OpenGL, w: u32, h: u32, exact: bool) !void {
    const target = self.last_target orelse return error.NoFrameYet;
    // An exact capture (T2458) is the frame drawn at that size, never one
    // from before a resize scaled to it.
    if (exact and (target.width != w or target.height != h)) return error.NotThatSize;
    self.captureThumbDrop();
    const c = &gl.glad.context;
    const len: usize = @as(usize, w) * @as(usize, h) * 4;

    if (self.snap_fbo == null) self.snap_fbo = try gl.Framebuffer.create();
    if (self.snap_rbo == null) self.snap_rbo = try gl.Renderbuffer.create();
    if (self.snap_w != w or self.snap_h != h) {
        {
            const rb = try self.snap_rbo.?.bind();
            defer rb.unbind();
            try rb.storage(.rgba, @intCast(w), @intCast(h));
        }
        {
            const fb = try self.snap_fbo.?.bind(.framebuffer);
            defer fb.unbind();
            try fb.renderbuffer(.color0, self.snap_rbo.?);
        }
        self.snap_w = w;
        self.snap_h = h;
    }

    // Copy raw values: without this the blit would linearize/encode sRGB
    // (same reasoning as present()).
    try gl.disable(gl.c.GL_FRAMEBUFFER_SRGB);
    defer gl.enable(gl.c.GL_FRAMEBUFFER_SRGB) catch |err| {
        log.err("Error re-enabling GL_FRAMEBUFFER_SRGB, err={}", .{err});
    };

    {
        const draw = try self.snap_fbo.?.bind(.draw);
        defer draw.unbind();
        const read = try target.framebuffer.bind(.read);
        defer read.unbind();
        gl.glad.context.BlitFramebuffer.?(
            0,
            0,
            @intCast(target.width),
            @intCast(target.height),
            0,
            0,
            @intCast(w),
            @intCast(h),
            gl.c.GL_COLOR_BUFFER_BIT,
            gl.c.GL_LINEAR,
        );
    }

    if (self.snap_pbo == 0) {
        var name: gl.c.GLuint = 0;
        c.GenBuffers.?(1, &name);
        if (name == 0) return error.OpenGLFailed;
        self.snap_pbo = name;
        self.snap_pbo_len = 0;
    }
    c.BindBuffer.?(gl.c.GL_PIXEL_PACK_BUFFER, self.snap_pbo);
    // Never left bound: every other `glReadPixels` on this context reads
    // into client memory, and a bound pack buffer would turn its pointer
    // into an offset.
    defer c.BindBuffer.?(gl.c.GL_PIXEL_PACK_BUFFER, 0);
    if (self.snap_pbo_len != len) {
        c.BufferData.?(gl.c.GL_PIXEL_PACK_BUFFER, @intCast(len), null, gl.c.GL_STREAM_READ);
        self.snap_pbo_len = len;
    }

    {
        const read = try self.snap_fbo.?.bind(.read);
        defer read.unbind();
        c.ReadBuffer.?(gl.c.GL_COLOR_ATTACHMENT0);
        c.PixelStorei.?(gl.c.GL_PACK_ALIGNMENT, 4);
        // Into the bound pack buffer at offset 0: queued, not waited on.
        c.ReadPixels.?(0, 0, @intCast(w), @intCast(h), gl.c.GL_BGRA, gl.c.GL_UNSIGNED_BYTE, null);
    }

    const fence = c.FenceSync.?(gl.c.GL_SYNC_GPU_COMMANDS_COMPLETE, 0);
    if (@intFromPtr(fence) == 0) return error.OpenGLFailed;
    // Submit now, so the fence can signal without this thread's next frame.
    c.Flush.?();
    self.snap_pending = .{
        .w = w,
        .h = h,
        .exact = exact,
        .fence = @intFromPtr(fence),
        .started = std.time.Instant.now() catch null,
    };
}

/// A thumbnail readback in flight (T2930, `snap_pending`).
pub const ThumbPending = struct {
    w: u32,
    h: u32,
    exact: bool,
    /// The `GLsync`, as `presPublish` keeps its fences.
    fence: usize,
    started: ?std.time.Instant,
};

/// The capture `captureThumbStart` left in flight, or null (T2930).
pub fn captureThumbPending(self: *const OpenGL) ?ThumbPending {
    return self.snap_pending;
}

/// Whether the capture in flight has reached its pixel buffer. Never waits
/// (T2930): it asks the fence with a zero timeout.
pub fn captureThumbReady(self: *OpenGL) bool {
    const p = self.snap_pending orelse return false;
    const c = &gl.glad.context;
    const r = c.ClientWaitSync.?(@ptrFromInt(p.fence), gl.c.GL_SYNC_FLUSH_COMMANDS_BIT, 0);
    return switch (r) {
        gl.c.GL_ALREADY_SIGNALED, gl.c.GL_CONDITION_SATISFIED => true,
        gl.c.GL_WAIT_FAILED => {
            // A fence the driver cannot wait on will never signal: give the
            // capture up so the request is retried from scratch.
            log.warn("hero snapshot fence wait failed", .{});
            self.captureThumbDrop();
            return false;
        },
        else => false,
    };
}

/// Copy the finished capture into `out` (len must be w*h*4 of the pending
/// capture) and retire it. Call only after `captureThumbReady` (T2930).
pub fn captureThumbFinish(self: *OpenGL, out: []u8) !void {
    const p = self.snap_pending orelse return error.NoCapture;
    defer self.captureThumbDrop();
    const len: usize = @as(usize, p.w) * @as(usize, p.h) * 4;
    if (out.len != len or self.snap_pbo_len != len) return error.BadBufferSize;
    const c = &gl.glad.context;
    c.BindBuffer.?(gl.c.GL_PIXEL_PACK_BUFFER, self.snap_pbo);
    defer c.BindBuffer.?(gl.c.GL_PIXEL_PACK_BUFFER, 0);
    const mapped = c.MapBufferRange.?(gl.c.GL_PIXEL_PACK_BUFFER, 0, @intCast(len), gl.c.GL_MAP_READ_BIT) orelse
        return error.OpenGLFailed;
    const src: [*]const u8 = @ptrCast(mapped);
    @memcpy(out, src[0..len]);
    if (c.UnmapBuffer.?(gl.c.GL_PIXEL_PACK_BUFFER) == gl.c.GL_FALSE) return error.OpenGLFailed;
}

/// Delete the thumbnail (`snap_*`) and corner-probe (`probe_*`) objects in
/// the current context (T2980), for `threadExit`. Takes `*const` like its
/// caller: the names are about to die with the renderer, so they are not
/// cleared.
fn releaseCaptureObjects(self: *const OpenGL) void {
    const ctx = &gl.glad.context;
    if (self.snap_pending) |p| ctx.DeleteSync.?(@ptrFromInt(p.fence));
    if (self.snap_pbo != 0) ctx.DeleteBuffers.?(1, &self.snap_pbo);
    if (self.snap_fbo) |f| f.destroy();
    if (self.snap_rbo) |r| r.destroy();
    if (self.probe_fbo) |f| f.destroy();
    if (self.probe_rbo) |r| r.destroy();
}

/// Abandon the capture in flight, if any (T2930).
pub fn captureThumbDrop(self: *OpenGL) void {
    const p = self.snap_pending orelse return;
    self.snap_pending = null;
    gl.glad.context.DeleteSync.?(@ptrFromInt(p.fence));
}

/// Returns the options to use when constructing buffers.
pub inline fn bufferOptions(self: OpenGL) bufferpkg.Options {
    _ = self;
    return .{
        .target = .array,
        .usage = .dynamic_draw,
    };
}

pub const instanceBufferOptions = bufferOptions;
pub const uniformBufferOptions = bufferOptions;
pub const fgBufferOptions = bufferOptions;
pub const bgBufferOptions = bufferOptions;
pub const imageBufferOptions = bufferOptions;
pub const bgImageBufferOptions = bufferOptions;

/// Returns the options to use when constructing textures.
pub inline fn textureOptions(self: OpenGL) Texture.Options {
    _ = self;
    return .{
        .format = .rgba,
        .internal_format = .srgba,
        .target = .@"2D",
        .min_filter = .linear,
        .mag_filter = .linear,
        .wrap_s = .clamp_to_edge,
        .wrap_t = .clamp_to_edge,
    };
}

/// Returns the options to use when constructing samplers.
pub inline fn samplerOptions(self: OpenGL) Sampler.Options {
    _ = self;
    return .{
        .min_filter = .linear,
        .mag_filter = .linear,
        .wrap_s = .clamp_to_edge,
        .wrap_t = .clamp_to_edge,
    };
}

/// Pixel format for image texture options.
pub const ImageTextureFormat = enum {
    /// 1 byte per pixel grayscale.
    gray,
    /// 4 bytes per pixel RGBA.
    rgba,
    /// 4 bytes per pixel BGRA.
    bgra,

    fn toPixelFormat(self: ImageTextureFormat) gl.Texture.Format {
        return switch (self) {
            .gray => .red,
            .rgba => .rgba,
            .bgra => .bgra,
        };
    }
};

/// Returns the options to use when constructing textures for images.
pub inline fn imageTextureOptions(
    self: OpenGL,
    format: ImageTextureFormat,
    srgb: bool,
) Texture.Options {
    _ = self;
    return .{
        .format = format.toPixelFormat(),
        .internal_format = if (srgb) .srgba else .rgba,
        .target = .@"2D",
        // TODO: Generate mipmaps for image textures and use
        //       linear_mipmap_linear filtering so that they
        //       look good even when scaled way down.
        .min_filter = .linear,
        .mag_filter = .linear,
        // TODO: Separate out background image options, use
        //       repeating coordinate modes so we don't have
        //       to do the modulus in the shader.
        .wrap_s = .clamp_to_edge,
        .wrap_t = .clamp_to_edge,
    };
}

/// Initializes a Texture suitable for the provided font atlas.
pub fn initAtlasTexture(
    self: *const OpenGL,
    atlas: *const font.Atlas,
) Texture.Error!Texture {
    _ = self;
    const format: gl.Texture.Format, const internal_format: gl.Texture.InternalFormat =
        switch (atlas.format) {
            .grayscale => .{ .red, .red },
            .bgra => .{ .bgra, .srgba },
            else => @panic("unsupported atlas format for OpenGL texture"),
        };

    return try Texture.init(
        .{
            .format = format,
            .internal_format = internal_format,
            .target = .Rectangle,
            .min_filter = .nearest,
            .mag_filter = .nearest,
            .wrap_s = .clamp_to_edge,
            .wrap_t = .clamp_to_edge,
        },
        atlas.size,
        atlas.size,
        null,
    );
}

/// Begin a frame.
pub inline fn beginFrame(
    self: *const OpenGL,
    /// Once the frame has been completed, the `frameCompleted` method
    /// on the renderer is called with the health status of the frame.
    renderer: *Renderer,
    /// The target is presented via the provided renderer's API when completed.
    target: *Target,
) !Frame {
    _ = self;
    return try Frame.begin(.{}, renderer, target);
}
