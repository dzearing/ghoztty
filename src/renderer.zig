//! Renderer implementation and utilities. The renderer is responsible for
//! taking the internal screen state and turning into some output format,
//! usually for a screen.
//!
//! The renderer is closely tied to the windowing system which usually
//! has to prepare the window for the given renderer using system-specific
//! APIs. The renderers in this package assume that the renderer is already
//! setup (OpenGL has a context, Vulkan has a surface, etc.)

const build_config = @import("build_config.zig");

const cursor = @import("renderer/cursor.zig");
const message = @import("renderer/message.zig");
const size = @import("renderer/size.zig");
pub const shadertoy = @import("renderer/shadertoy.zig");
pub const Backend = @import("renderer/backend.zig").Backend;
pub const GenericRenderer = @import("renderer/generic.zig").Renderer;
pub const Metal = @import("renderer/Metal.zig");
pub const OpenGL = @import("renderer/OpenGL.zig");
pub const WebGL = @import("renderer/WebGL.zig");
pub const Options = @import("renderer/Options.zig");
pub const Overlay = @import("renderer/Overlay.zig");
pub const Thread = @import("renderer/Thread.zig");
pub const low_power = @import("renderer/low_power.zig");
pub const pace = @import("renderer/pace.zig");
pub const State = @import("renderer/State.zig");
pub const CursorStyle = cursor.Style;
pub const Message = message.Message;
pub const Size = size.Size;
pub const Coordinate = size.Coordinate;
pub const CellSize = size.CellSize;
pub const ScreenSize = size.ScreenSize;
pub const GridSize = size.GridSize;
pub const Padding = size.Padding;
pub const cursorStyle = cursor.style;
pub const cursorBlinkMatters = cursor.blinkMatters;
pub const lib = @import("lib/main.zig");

/// The implementation to use for the renderer. This is comptime chosen
/// so that every build has exactly one renderer implementation.
pub const Renderer = switch (build_config.renderer) {
    .metal => GenericRenderer(Metal),
    .opengl => GenericRenderer(OpenGL),
    .webgl => WebGL,
};

/// The health status of a renderer. These must be shared across all
/// renderers even if some states aren't reachable so that our API users
/// can use the same enum for all renderers.
pub const Health = enum(c_int) {
    healthy,
    unhealthy,

    test "ghostty.h Health" {
        try lib.checkGhosttyHEnum(Health, "GHOSTTY_RENDERER_HEALTH_");
    }
};

test {
    // Our comptime-chosen renderer
    _ = Renderer;

    _ = @import("renderer/generic.zig");
    _ = @import("renderer/wake_coalesce.zig");
    _ = @import("renderer/gl_report.zig");
    _ = @import("renderer/upload_diff.zig");
    _ = @import("renderer/low_power.zig");
    _ = @import("renderer/pace.zig");
    _ = @import("renderer/storage_trim.zig");
    _ = @import("renderer/gl_loader.zig");
    _ = @import("renderer/gl_robust.zig");
    _ = @import("renderer/gl_trace.zig");
    _ = @import("renderer/opengl/pipeline_gl_test.zig");
    _ = @import("renderer/gl_comp_present.zig");
    _ = @import("renderer/gl_comp_pool.zig");
    _ = @import("renderer/present_stamps.zig");
    _ = @import("renderer/gl_window_presenter.zig");
    _ = @import("renderer/comp_overlay.zig");
    _ = @import("renderer/comp_zstack.zig");
    _ = @import("renderer/comp_hold.zig");
    _ = @import("renderer/comp_tree.zig");
    _ = cursor;
    _ = message;
    _ = shadertoy;
    _ = size;
    _ = Thread;
    _ = State;
}
