//! `ghoztty-launcher.exe` / `ghoztty-launcher.com` - the stable launcher of
//! the side-by-side install (T4088, step 1 = T4117;
//! `src/apprt/win32/sbs_launcher_main.zig`). Windows targets only.
//!
//! Two links of the same few-hundred-line root rather than one link plus the
//! app's subsystem patch: the GUI copy (installed as `ghoztty.exe` and
//! `ghoztty-agent.exe`) must open no console behind a Start-menu click, and
//! the console copy (installed as `ghoztty.com`) must hold the caller's
//! console so a pipeline's output and exit code come back through it. Debug
//! keeps both on the console, the same rule as `ghoztty.exe`, so a dev run
//! shows the launcher's own complaint.
//!
//! The MSI does not list them. They are installed into `zig-out/bin` for the
//! acceptance script (`test/win32/sbs-launcher.ps1`), ghoztty-setup.exe
//! embeds both and writes them at the side-by-side root (T4157), and the
//! release's portable ZIP carries both (T4163) so an installed copy can lay
//! out that root from `app-<v>` itself (`update_sbs.root_images`).

const Launcher = @This();

const std = @import("std");
const Config = @import("Config.zig");
const setMsvcGuiEntry = @import("win32_entry.zig").setMsvcGuiEntry;

gui_step: *std.Build.Step.InstallArtifact,
console_step: *std.Build.Step.InstallFile,
/// The two links themselves, for ghoztty-setup.exe to embed (T4157).
gui: *std.Build.Step.Compile,
console: *std.Build.Step.Compile,

pub fn init(b: *std.Build, cfg: *const Config) Launcher {
    const gui = link(b, cfg, "ghoztty-launcher", if (cfg.optimize == .Debug) .Console else .Windows);
    const console = link(b, cfg, "ghoztty-launcher-console", .Console);
    return .{
        .gui_step = b.addInstallArtifact(gui, .{}),
        .console_step = b.addInstallBinFile(console.getEmittedBin(), "ghoztty-launcher.com"),
        .gui = gui,
        .console = console,
    };
}

fn link(
    b: *std.Build,
    cfg: *const Config,
    name: []const u8,
    subsystem: std.Target.SubSystem,
) *std.Build.Step.Compile {
    const exe = b.addExecutable(.{
        .name = name,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/apprt/win32/sbs_launcher_main.zig"),
            .target = cfg.target,
            .optimize = cfg.optimize,
            .strip = cfg.strip,
        }),
        .use_llvm = true,
    });
    exe.subsystem = subsystem;
    if (subsystem == .Windows) setMsvcGuiEntry(exe);
    exe.linkSystemLibrary("user32");
    // The app's icon and version block, so the pinned shortcut and the
    // Explorer properties of the stable `ghoztty.exe` read as Ghoztty.
    const file_ver = cfg.windows_file_version;
    exe.addWin32ResourceFile(.{
        .file = b.path("dist/windows/ghostty.rc"),
        .flags = &.{
            "/d", b.fmt("GHOZTTY_FILE_VER={d},{d},{d},{d}", .{
                file_ver[0], file_ver[1], file_ver[2], file_ver[3],
            }),
            "/d", b.fmt("GHOZTTY_FILE_VER_STR=\"{d}.{d}.{d}.{d}\"", .{
                file_ver[0], file_ver[1], file_ver[2], file_ver[3],
            }),
        },
    });
    return exe;
}

pub fn install(self: *const Launcher) void {
    const b = self.gui_step.step.owner;
    b.getInstallStep().dependOn(&self.gui_step.step);
    b.getInstallStep().dependOn(&self.console_step.step);
}
