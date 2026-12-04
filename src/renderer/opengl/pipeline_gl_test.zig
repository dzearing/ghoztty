//! Real-GL check that a render pipeline gives back every object it made
//! (T2980). Windows only: it makes a hidden window, a WGL context on it
//! through the same loader the renderer uses, and asks the driver whether the
//! names `Pipeline.init` created still exist after `deinit`.
//!
//! The window is never shown, so the test takes no focus. A box whose OpenGL
//! cannot give a 4.3 context (Remote Desktop's GDI Generic) skips rather than
//! fails: the renderer refuses such a context too.

const std = @import("std");
const builtin = @import("builtin");
const gl = @import("opengl");
const Pipeline = @import("Pipeline.zig");

const vs =
    \\#version 430 core
    \\void main() { gl_Position = vec4(0.0, 0.0, 0.0, 1.0); }
;
const fs =
    \\#version 430 core
    \\out vec4 color;
    \\void main() { color = vec4(1.0); }
;

test "Pipeline.deinit deletes its framebuffer, vertex array and program, a hundred times over (T2980)" {
    if (comptime builtin.os.tag != .windows) return error.SkipZigTest;

    const w32 = @import("../../apprt/win32/win32.zig");
    const gl_loader = @import("../gl_loader.zig");
    const gl_robust = @import("../gl_robust.zig");

    const class = std.unicode.utf8ToUtf16LeStringLiteral("STATIC");
    const title = std.unicode.utf8ToUtf16LeStringLiteral("");
    const hwnd = w32.CreateWindowExW(
        0,
        class,
        title,
        w32.WS_POPUP,
        0,
        0,
        16,
        16,
        null,
        null,
        w32.GetModuleHandleW(null),
        null,
    ) orelse return error.SkipZigTest;
    defer _ = w32.DestroyWindow(hwnd);
    const hdc = w32.GetDC(hwnd) orelse return error.SkipZigTest;
    defer _ = w32.ReleaseDC(hwnd, hdc);

    const pfd = std.mem.zeroInit(w32.PIXELFORMATDESCRIPTOR, .{
        .nSize = @sizeOf(w32.PIXELFORMATDESCRIPTOR),
        .nVersion = 1,
        .dwFlags = w32.PFD_DRAW_TO_WINDOW | w32.PFD_SUPPORT_OPENGL | w32.PFD_DOUBLEBUFFER,
        .iPixelType = w32.PFD_TYPE_RGBA,
        .cColorBits = 32,
        .cAlphaBits = 8,
        .cDepthBits = 24,
        .cStencilBits = 8,
    });
    const api = gl_loader.active();
    const format = api.choosePixelFormat(@ptrCast(hdc), &pfd);
    if (format == 0) return error.SkipZigTest;
    if (api.setPixelFormat(@ptrCast(hdc), format, &pfd) == 0) return error.SkipZigTest;

    const created = gl_robust.createContext(@ptrCast(hdc)) orelse return error.SkipZigTest;
    defer _ = api.deleteContext(created.hglrc);
    if (api.makeCurrent(@ptrCast(hdc), created.hglrc) == 0) return error.SkipZigTest;
    defer _ = api.makeCurrent(null, null);

    const loader: gl_loader.GladLoadFn = gl_loader.gladLoad;
    const version = gl.glad.load(loader) catch return error.SkipZigTest;
    const major = gl.glad.versionMajor(@intCast(version));
    const minor = gl.glad.versionMinor(@intCast(version));
    if (major < 4 or (major == 4 and minor < 3)) return error.SkipZigTest;

    const ctx = &gl.glad.context;
    var i: usize = 0;
    while (i < 100) : (i += 1) {
        const p = try Pipeline.init(null, .{ .vertex_fn = vs, .fragment_fn = fs });
        // Positive control: init bound both, so the driver knows them now.
        try std.testing.expect(ctx.IsFramebuffer.?(p.fbo.id) == gl.c.GL_TRUE);
        try std.testing.expect(ctx.IsVertexArray.?(p.vao.id) == gl.c.GL_TRUE);
        try std.testing.expect(ctx.IsProgram.?(p.program.id) == gl.c.GL_TRUE);

        p.deinit();
        try std.testing.expect(ctx.IsFramebuffer.?(p.fbo.id) == gl.c.GL_FALSE);
        try std.testing.expect(ctx.IsVertexArray.?(p.vao.id) == gl.c.GL_FALSE);
        try std.testing.expect(ctx.IsProgram.?(p.program.id) == gl.c.GL_FALSE);
    }
}
