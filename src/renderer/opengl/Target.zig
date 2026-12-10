//! Represents a render target.
//!
//! In this case, an OpenGL renderbuffer-backed framebuffer.
const Self = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const gl = @import("opengl");

const log = std.log.scoped(.opengl);

/// Options for initializing a Target
pub const Options = struct {
    /// Desired width
    width: usize,
    /// Desired height
    height: usize,

    /// Internal format for the renderbuffer.
    internal_format: gl.Texture.InternalFormat,

    /// Allocate in `grow_bucket` steps and let `resizeInPlace` take any size
    /// that fits (Win32, T2577): a window-edge drag changes the size on every
    /// step, and a new renderbuffer and framebuffer per step was most of the
    /// first frame at each size. The frame is drawn and read in the bottom-left
    /// `width` x `height`, which the viewport and every blit already bound.
    grow_only: bool = false,
};

/// See `Options.grow_only`.
pub const grow_bucket: usize = 256;

/// The storage `init` gives a `need` px side.
pub fn capacityFor(need: usize, grow_only: bool) usize {
    if (!grow_only) return need;
    // The 1x1 placeholder a released (or brand-new) frame holds stays 1x1
    // (T3142): rounded up it was 256x256 = 256 KB per released pane, kept
    // by the very release meant to give it back. No real size grows into
    // it in place, so the bucket buys nothing there.
    if (need <= 1) return 1;
    return (std.math.divCeil(usize, @max(need, 1), grow_bucket) catch unreachable) * grow_bucket;
}

/// The underlying `gl.Framebuffer` instance.
framebuffer: gl.Framebuffer,

/// The underlying `gl.Renderbuffer` instance.
renderbuffer: gl.Renderbuffer,

/// Current width of this target.
width: usize,
/// Current height of this target.
height: usize,

/// The renderbuffer's own size, at least `width` x `height`.
alloc_width: usize = 0,
alloc_height: usize = 0,
grow_only: bool = false,

pub fn init(opts: Options) !Self {
    const aw = capacityFor(opts.width, opts.grow_only);
    const ah = capacityFor(opts.height, opts.grow_only);
    const rbo = try gl.Renderbuffer.create();
    const bound_rbo = try rbo.bind();
    defer bound_rbo.unbind();
    try bound_rbo.storage(
        opts.internal_format,
        @intCast(aw),
        @intCast(ah),
    );

    const fbo = try gl.Framebuffer.create();
    const bound_fbo = try fbo.bind(.framebuffer);
    defer bound_fbo.unbind();
    try bound_fbo.renderbuffer(.color0, rbo);

    return .{
        .framebuffer = fbo,
        .renderbuffer = rbo,
        .width = opts.width,
        .height = opts.height,
        .alloc_width = aw,
        .alloc_height = ah,
        .grow_only = opts.grow_only,
    };
}

/// Take a new size without new storage, when the target is `grow_only` and
/// the size fits what it has. False: the caller makes a new target.
pub fn resizeInPlace(self: *Self, width: usize, height: usize) bool {
    if (!self.grow_only or width > self.alloc_width or height > self.alloc_height) return false;
    self.width = width;
    self.height = height;
    return true;
}

/// Bytes the renderbuffer really holds (4 per pixel of its storage, which
/// a `grow_only` target rounds up past `width` x `height`; T3142).
pub fn storageBytes(self: *const Self) usize {
    const w = @max(self.alloc_width, self.width);
    const h = @max(self.alloc_height, self.height);
    return w * h * 4;
}

/// The storage is bigger than a fresh `init` at the current size would make
/// (T2974): what `resizeInPlace` kept from a larger size. Only a `grow_only`
/// target can be.
pub fn oversized(self: *const Self) bool {
    if (!self.grow_only) return false;
    return self.alloc_width > capacityFor(self.width, true) or
        self.alloc_height > capacityFor(self.height, true);
}

test "a grow-only target takes any size that fits and rounds its storage up" {
    try std.testing.expectEqual(@as(usize, 512), capacityFor(469, true));
    try std.testing.expectEqual(@as(usize, 256), capacityFor(256, true));
    try std.testing.expectEqual(@as(usize, 469), capacityFor(469, false));
    var t: Self = .{ .framebuffer = undefined, .renderbuffer = undefined, .width = 469, .height = 723, .alloc_width = 512, .alloc_height = 768, .grow_only = true };
    try std.testing.expect(t.resizeInPlace(451, 723));
    try std.testing.expectEqual(@as(usize, 451), t.width);
    try std.testing.expect(t.resizeInPlace(512, 768));
    try std.testing.expect(!t.resizeInPlace(513, 700));
    // T2974: 512x768 storage at 451x723 is one bucket, not oversized; at
    // 200x723 the width is a bucket too many.
    try std.testing.expect(t.resizeInPlace(451, 723));
    try std.testing.expect(!t.oversized());
    try std.testing.expect(t.resizeInPlace(200, 723));
    try std.testing.expect(t.oversized());
    try std.testing.expectEqual(@as(usize, 512 * 768 * 4), t.storageBytes());
    t.grow_only = false;
    try std.testing.expect(!t.oversized());
    try std.testing.expect(!t.resizeInPlace(400, 400));
}

test "a released frame's 1x1 placeholder is not rounded up to a bucket (T3142)" {
    try std.testing.expectEqual(@as(usize, 1), capacityFor(1, true));
    try std.testing.expectEqual(@as(usize, 1), capacityFor(0, true));
    try std.testing.expectEqual(@as(usize, 256), capacityFor(2, true));
    const p: Self = .{ .framebuffer = undefined, .renderbuffer = undefined, .width = 1, .height = 1, .alloc_width = capacityFor(1, true), .alloc_height = capacityFor(1, true), .grow_only = true };
    try std.testing.expectEqual(@as(usize, 4), p.storageBytes());
    // A target grown to 512x768 and shrunk in place to 1x1 is oversized.
    var t: Self = .{ .framebuffer = undefined, .renderbuffer = undefined, .width = 1, .height = 1, .alloc_width = 512, .alloc_height = 768, .grow_only = true };
    try std.testing.expect(t.oversized());
    try std.testing.expect(!t.resizeInPlace(600, 1));
}

pub fn deinit(self: *Self) void {
    self.framebuffer.destroy();
    self.renderbuffer.destroy();
}
