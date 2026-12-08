const std = @import("std");
const thread_stack = @import("thread_stack.zig");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const build_config = @import("../build_config.zig");
// OpenUrl.Kind from its leaf: open.zig is reachable from almost every file
// in src/, and apprt.zig from here would put the whole app in every test
// binary, the session agent's included (T1331).
const OpenUrlKind = @import("../apprt/open_url_kind.zig").Kind;
// What the Linux AppImage's AppRun changed (T3658). A pure leaf with no GTK
// imports, so every lane compiles it.
const appimage_env = @import("../apprt/gtk/appimage_env.zig");

const log = std.log.scoped(.@"os-open");

/// Open a URL in the default handling application.
///
/// Any output on stderr is logged as a warning in the application logs.
/// Output on stdout is ignored. The allocator is used to buffer the
/// log output and may allocate from another thread.
///
/// This function is purposely simple for the sake of providing
/// some portable way to open URLs. If you are implementing an
/// apprt for Ghostty, you should consider doing something special-cased
/// for your platform.
pub fn open(
    alloc: Allocator,
    kind: OpenUrlKind,
    url: []const u8,
) !void {
    var exe: std.process.Child = switch (builtin.os.tag) {
        .linux, .freebsd => .init(
            &.{ "xdg-open", url },
            alloc,
        ),

        .windows => .init(
            &.{ "rundll32", "url.dll,FileProtocolHandler", url },
            alloc,
        ),

        .macos => .init(
            switch (kind) {
                .text => &.{ "open", "-t", url },
                .html, .unknown => &.{ "open", url },
            },
            alloc,
        ),

        .ios => return error.Unimplemented,
        else => @compileError("unsupported OS"),
    };

    // Pipe stdout/stderr so we can collect output from the command.
    // This must be set before spawning the process.
    exe.stdout_behavior = .Pipe;
    exe.stderr_behavior = .Pipe;

    // The opener (and the browser it starts) must not run with the
    // libraries a snap or our AppImage bundled for THIS process.
    var opener_env = try openerEnv(alloc);
    defer if (opener_env) |*env| env.deinit();
    if (opener_env) |*env| exe.env_map = env;

    // Spawn the process on our same thread so we can detect failure
    // quickly.
    try exe.spawn();

    // Create a thread that handles collecting output and reaping
    // the process. This is done in a separate thread because SOME
    // open implementations block and some do not. It's easier to just
    // spawn a thread to handle this so that we never block.
    const thread = try std.Thread.spawn(thread_stack.config, openThread, .{ alloc, exe });
    thread.detach();
}

/// The environment `xdg-open` runs in, or null for this process's own.
fn openerEnv(alloc: Allocator) !?std.process.EnvMap {
    switch (builtin.os.tag) {
        .linux, .freebsd => {},
        else => return null,
    }
    var env = try std.process.getEnvMap(alloc);
    errdefer env.deinit();
    if (try scrubOpenerEnv(alloc, &env, build_config.snap)) return env;
    env.deinit();
    return null;
}

/// Drop what this process's launcher bundled from `env`, a copy of this
/// process's environment, before it reaches the opener. True when the opener
/// needs `env` rather than this process's own environment.
///
/// - In the snap the launcher exports LD_LIBRARY_PATH pointing at the snap's
///   bundled libraries, so it goes.
/// - Our AppImage's AppRun points LD_LIBRARY_PATH, GIO, GStreamer and
///   gdk-pixbuf at its mount (T3658); a host browser started with them loads
///   the AppImage's libraries, and every path dies with the mount. They are
///   given back exactly as a pane's shell gets them (T3797).
fn scrubOpenerEnv(alloc: Allocator, env: *std.process.EnvMap, snap: bool) !bool {
    var changed = false;
    if (snap) {
        env.remove("LD_LIBRARY_PATH");
        changed = true;
    }
    if (appimage_env.fromAppRun(env)) {
        try appimage_env.restore(alloc, env);
        changed = true;
    }
    return changed;
}

fn openThread(alloc: Allocator, exe_: std.process.Child) !void {
    // 50 KiB is the default value used by std.process.Child.run and should
    // be enough to get the output we care about.
    const output_max_size = 50 * 1024;

    var stdout: std.ArrayListUnmanaged(u8) = .{};
    var stderr: std.ArrayListUnmanaged(u8) = .{};
    defer {
        stdout.deinit(alloc);
        stderr.deinit(alloc);
    }

    // Copy the exe so it is non-const. This is necessary because wait()
    // requires a mutable reference and we can't have one as a thread
    // param.
    var exe = exe_;
    try exe.collectOutput(alloc, &stdout, &stderr, output_max_size);
    _ = try exe.wait();

    // If we have any stderr output we log it. This makes it easier for
    // users to debug why some open commands may not work as expected.
    if (stderr.items.len > 0) log.warn("wait stderr={s}", .{stderr.items});
}

test "open: the opener gets AppRun's changes undone (T3797)" {
    const testing = std.testing;
    var env = std.process.EnvMap.init(testing.allocator);
    defer env.deinit();
    try env.put("LD_LIBRARY_PATH", "/tmp/.mount_x/usr/lib");
    try env.put("GIO_MODULE_DIR", "/tmp/.mount_x/usr/lib/gio/modules");
    try env.put("XDG_DATA_DIRS", "/tmp/.mount_x/usr/share:/orig/share");
    try env.put("GHOZTTY_APPIMAGE_ORIG_XDG_DATA_DIRS", "/orig/share");
    try env.put("GHOZTTY_APPIMAGE_UNSET", "LD_LIBRARY_PATH:GIO_MODULE_DIR");
    try env.put("APPIMAGE", "/home/u/Ghoztty.AppImage");
    try env.put("PATH", "/usr/bin");

    try testing.expect(try scrubOpenerEnv(testing.allocator, &env, false));
    try testing.expect(env.get("LD_LIBRARY_PATH") == null);
    try testing.expect(env.get("GIO_MODULE_DIR") == null);
    try testing.expect(env.get("APPIMAGE") == null);
    try testing.expect(env.get("GHOZTTY_APPIMAGE_UNSET") == null);
    try testing.expect(env.get("GHOZTTY_APPIMAGE_ORIG_XDG_DATA_DIRS") == null);
    try testing.expectEqualStrings("/orig/share", env.get("XDG_DATA_DIRS").?);
    try testing.expectEqualStrings("/usr/bin", env.get("PATH").?);
}

test "open: outside a snap or our AppImage the opener keeps this environment" {
    const testing = std.testing;
    var env = std.process.EnvMap.init(testing.allocator);
    defer env.deinit();
    try env.put("LD_LIBRARY_PATH", "/opt/mine");
    try env.put("APPIMAGE", "/hand/set");

    try testing.expect(!try scrubOpenerEnv(testing.allocator, &env, false));
    try testing.expectEqualStrings("/opt/mine", env.get("LD_LIBRARY_PATH").?);
    try testing.expectEqualStrings("/hand/set", env.get("APPIMAGE").?);
}

test "open: in the snap LD_LIBRARY_PATH goes" {
    const testing = std.testing;
    var env = std.process.EnvMap.init(testing.allocator);
    defer env.deinit();
    try env.put("LD_LIBRARY_PATH", "/snap/ghostty/current/lib");
    try env.put("HOME", "/home/u");

    try testing.expect(try scrubOpenerEnv(testing.allocator, &env, true));
    try testing.expect(env.get("LD_LIBRARY_PATH") == null);
    try testing.expectEqualStrings("/home/u", env.get("HOME").?);
}
