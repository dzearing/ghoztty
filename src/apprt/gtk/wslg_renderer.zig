//! Picking GTK's renderer under WSLg (T3796).
//!
//! GTK 4.14's default renderer (`ngl`, the GskGpu one) keeps every texture it
//! draws in a device-wide cache for a few seconds. A `GtkGLArea` - every
//! terminal pane - hands it a new GL texture each frame, so when a pane or a
//! window closes, `gtk_gl_area_unrealize` always finds textures the cache
//! still holds and copies each back from the GPU (`gdk_gl_texture_release`,
//! gtkglarea.c `delete_one_texture`). Under WSLg's Mesa `d3d12` driver that
//! copy-back crashes (SIGSEGV at 0x8 in libgallium) or never returns (a
//! futex wait), and the whole app goes with it - measured 2026-11-28 with
//! `test/linux/window-close-hang.sh` (40 window closes per run): about one
//! run in two failed on `ngl`. Turning off GDK's GL fences, Mesa's glthread or
//! its threaded context, or a `glFinish` before the unrealize did not help.
//!
//! The older `gl` renderer imports a GL area's texture by id and caches
//! nothing, so by the time the pane unrealizes nothing holds the texture and
//! there is nothing to copy back: 3 runs of 40 closes, 120 of 120 clean. So the
//! app picks it, before GTK initializes, when:
//!
//! - this is WSL (`/dev/dxg` exists - no other Linux has it);
//! - GTK is older than 4.16, the range measured (Ubuntu 24.04 ships 4.14);
//!   a newer GTK is left on its own default until someone measures it;
//! - the user set no `GSK_RENDERER` - even an empty one is their choice.
//!
//! `Surface` already strips `GSK_RENDERER` from every child's environment,
//! so the override never reaches a shell. The decision is pure, so it runs in
//! the none lane on every seat; `class/application.zig` reads the
//! environment and sets it.
const std = @import("std");

pub const env_name = "GSK_RENDERER";
pub const renderer = "gl";

pub const Inputs = struct {
    /// `/dev/dxg` exists.
    dxg: bool,
    /// The runtime GTK is older than 4.16.
    gtk_before_4_16: bool,
    /// `$GSK_RENDERER`, null when unset.
    gsk_renderer: ?[]const u8,
};

pub const Decision = enum {
    /// Set `GSK_RENDERER=gl` before GTK initializes.
    set,
    /// Not WSL: GTK's default is the right one.
    not_wsl,
    /// A GTK newer than the measured range: its default stands.
    untested_gtk,
    /// The user chose a renderer; leave it.
    user_choice,
};

pub fn decide(in: Inputs) Decision {
    if (!in.dxg) return .not_wsl;
    if (in.gsk_renderer != null) return .user_choice;
    if (!in.gtk_before_4_16) return .untested_gtk;
    return .set;
}

test "wslg renderer: WSL on GTK 4.14 with nothing chosen gets the gl renderer" {
    try std.testing.expectEqual(Decision.set, decide(.{ .dxg = true, .gtk_before_4_16 = true, .gsk_renderer = null }));
}

test "wslg renderer: never touches a box without /dev/dxg" {
    try std.testing.expectEqual(Decision.not_wsl, decide(.{ .dxg = false, .gtk_before_4_16 = true, .gsk_renderer = null }));
    try std.testing.expectEqual(Decision.not_wsl, decide(.{ .dxg = false, .gtk_before_4_16 = false, .gsk_renderer = "ngl" }));
}

test "wslg renderer: a user's GSK_RENDERER wins, even an empty one" {
    try std.testing.expectEqual(Decision.user_choice, decide(.{ .dxg = true, .gtk_before_4_16 = true, .gsk_renderer = "ngl" }));
    try std.testing.expectEqual(Decision.user_choice, decide(.{ .dxg = true, .gtk_before_4_16 = true, .gsk_renderer = "" }));
}

test "wslg renderer: a GTK outside the measured range keeps its default" {
    try std.testing.expectEqual(Decision.untested_gtk, decide(.{ .dxg = true, .gtk_before_4_16 = false, .gsk_renderer = null }));
}
