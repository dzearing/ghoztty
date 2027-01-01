//! Windows terminal gestures (T4677). The terminal core owns matching; this
//! module owns only the OS boundary and the native link menu.
const std = @import("std");
const builtin = @import("builtin");
const apprt = @import("../../apprt.zig");
const input = @import("../../input.zig");
const Surface = @import("Surface.zig");
const w32 = @import("win32.zig");
const policy = @import("terminal_link_target.zig");
const banner_link = @import("banner_link.zig");
const launch = @import("app_launch.zig");
const log = std.log.scoped(.win32);

extern "kernel32" fn GetDriveTypeW(root: [*:0]const u16) callconv(.winapi) u32;
extern "kernel32" fn GetFileAttributesW(path: [*:0]const u16) callconv(.winapi) u32;

/// Reject mapped network drives, reparse points (including parent junctions),
/// directories and missing documents before giving the path to the shell.
/// `path` is a private, drive-rooted buffer with a validated extension.
pub fn localDocumentExists(path: [:0]u16) bool {
    const root = [_:0]u16{ path[0], ':', '\\' };
    switch (GetDriveTypeW(&root)) {
        2, 3, 5, 6 => {}, // removable, fixed, optical, RAM
        else => return false,
    }
    for (path) |*c| if (c.* == '/') {
        c.* = '\\';
    };
    var i: usize = 3;
    while (i <= path.len) : (i += 1) {
        if (i != path.len and path[i] != '\\') continue;
        const saved = path[i];
        path[i] = 0;
        const attr = GetFileAttributesW(path.ptr);
        path[i] = saved;
        if (attr == 0xffffffff or (attr & std.os.windows.FILE_ATTRIBUTE_REPARSE_POINT) != 0) return false;
        if ((attr & std.os.windows.FILE_ATTRIBUTE_DIRECTORY != 0) != (i != path.len)) return false;
    }
    return true;
}

/// Expand only an explicit root. Never resolve bare OSC 8 text as a filename
/// in the UI process's working directory or search PATH for a program.
fn expand(surface: *Surface, alloc: std.mem.Allocator, raw: []const u8) ![]const u8 {
    if (raw.len < 2) return raw;
    var rest: []const u8 = undefined;
    const base: []const u8 = if (launch.envPathNeedsExpansion(raw)) env: {
        const end = std.mem.indexOfScalarPos(u8, raw, 1, '%').?;
        rest = raw[end + 2 ..];
        break :env try std.process.getEnvVarOwned(alloc, raw[1..end]);
    } else if (raw[0] == '~' and (raw[1] == '/' or raw[1] == '\\')) home: {
        rest = raw[2..];
        break :home try std.process.getEnvVarOwned(alloc, "USERPROFILE");
    } else if (std.mem.startsWith(u8, raw, ".\\") or std.mem.startsWith(u8, raw, "./") or
        std.mem.startsWith(u8, raw, "..\\") or std.mem.startsWith(u8, raw, "../") or policy.bareRelative(raw))
    cwd: {
        rest = raw;
        break :cwd surface.livePwd(alloc) orelse surface.pwd orelse return error.UnknownWorkingDirectory;
    } else return raw;
    if (rest.len == 0 or rest[0] == '/' or rest[0] == '\\' or std.mem.indexOfScalar(u8, rest, ':') != null or
        base.len < 3 or base[1] != ':' or (base[2] != '/' and base[2] != '\\')) return error.InvalidRoot;
    return std.fs.path.resolve(alloc, &.{ base, rest });
}

fn notify(surface: *Surface, message: []const u8) void {
    log.warn("terminal link: {s}", .{message});
    // The isolated recorder must not put a notification on the input desktop.
    if (@import("open_url_seam.zig").logPath(std.heap.page_allocator)) |path| {
        std.heap.page_allocator.free(path);
        return;
    }
    surface.app.showDesktopNotificationText("Ghoztty link", message);
}

pub fn openTerminalLink(surface: *Surface, target: []const u8, ctrl: bool) void {
    if (builtin.is_test) return;
    if (ctrl and banner_link.kindOf(target) == .command) {
        _ = surface.app.handleUrlSchemeLink(surface.parent_window.hwnd, surface.scale, target);
        return;
    }
    const failed = "Windows could not open this link. Check the destination and default app.";
    if (policy.isWeb(target) or (ctrl and policy.ctrlScheme(target))) {
        if (!launch.tryOpenUrl(surface.app, target, .normal)) notify(surface, failed);
        return;
    }
    var arena = std.heap.ArenaAllocator.init(surface.app.core_app.alloc);
    defer arena.deinit();
    const raw = expand(surface, arena.allocator(), target) catch return notify(surface, "Could not resolve the document path.");
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = policy.document(raw, &buf) orelse return notify(surface, "This link is not a supported website or local document.");
    if (!launch.tryOpenUrl(surface.app, path, .terminal_document)) notify(surface, failed);
}

/// Track only over the grid. A composition banner and scrollbar can take
/// motion inside this same HWND, so WM_MOUSELEAVE alone is not enough.
pub fn track(surface: *Surface, hwnd: w32.HWND) void {
    if (surface.link_leave_tracked or !surface.core_surface_ready or !surface.core_surface.mouse.over_link) return;
    // TrackMouseEvent watches the physical pointer. Off the input desktop
    // there is none: every posted move would immediately produce a spurious
    // WM_MOUSELEAVE. Explicit leave messages and moves into chrome still clear.
    if (!w32.onInputDesktop()) return;
    var event: w32.TRACKMOUSEEVENT = .{
        .cbSize = @sizeOf(w32.TRACKMOUSEEVENT),
        .dwFlags = w32.TME_LEAVE,
        .hwndTrack = hwnd,
        .dwHoverTime = 0,
    };
    surface.link_leave_tracked = w32.TrackMouseEvent(&event) != 0;
}

pub fn leave(surface: *Surface) void {
    surface.link_leave_tracked = false;
    if (!surface.core_surface_ready or surface.mouse_button_mask != 0 or !surface.core_surface.mouse.over_link) return;
    surface.last_cursor_client = null;
    surface.core_surface.cursorPosCallback(.{ .x = -1, .y = -1 }, null) catch {};
}

fn stillOwns(surface: *Surface, hwnd: w32.HWND) bool {
    return w32.GetWindowLongPtrW(hwnd, w32.GWLP_USERDATA) == @as(isize, @bitCast(@intFromPtr(surface)));
}

/// GetCursorPos may be several messages ahead. The core asks the runtime for
/// coordinates inside the callback, so override only that dynamic extent.
pub fn dispatchButton(surface: *Surface, pos: apprt.CursorPos, action: input.MouseButtonState, button: input.MouseButton, mods: input.Mods) !bool {
    const hwnd = surface.hwnd orelse return true;
    const saved = surface.button_pos;
    surface.button_pos = pos;
    defer if (stillOwns(surface, hwnd)) {
        surface.button_pos = saved;
        track(surface, hwnd); // A button can position the cursor without a preceding move.
    };
    return surface.core_surface.mouseButtonCallback(action, button, mods);
}

/// Run before acquiring capture or forwarding a right-press. Non-link
/// clicks, Ctrl-right word selection and custom right-click actions retain
/// their original path. The menu owns an independent copy through its modal
/// loop: output can reflow or the OSC 8 label can disappear underneath it.
pub fn webMenu(surface: *Surface, mods: input.Mods, pos: apprt.CursorPos, client: w32.POINT) bool {
    if (mods.ctrl or mods.alt or mods.super or mods.shift or surface.mouse_button_mask != 0 or
        surface.core_surface.config.right_click_action != .@"context-menu") return false;
    const hwnd = surface.hwnd orelse return false;
    const alloc = surface.app.core_app.alloc;
    const hit = surface.core_surface.linkMenuTargetAt(alloc, pos, mods) catch return false;
    // The bubble stays up beside the menu, so it must name the same address.
    _ = surface.core_surface.syncLinkHover(pos, hit);
    const target = hit orelse return false;
    defer alloc.free(target);
    if (!policy.isWeb(target)) return false;
    const menu = w32.CreatePopupMenu() orelse return false;
    defer _ = w32.DestroyMenu(menu);
    var buf: [banner_link.MAX_ITEMS]banner_link.Item = undefined;
    for (banner_link.build(.web, &buf)) |item| switch (item) {
        .separator => _ = w32.AppendMenuW(menu, w32.MF_SEPARATOR, 0, null),
        .cmd => |c| _ = w32.AppendMenuW(menu, w32.MF_STRING, @intFromEnum(c.id), c.title.ptr),
    };
    var pt = client;
    if (w32.ClientToScreen(hwnd, &pt) == 0) return false;
    const cmd = w32.TrackPopupMenuEx(menu, w32.TPM_LEFTALIGN | w32.TPM_TOPALIGN | w32.TPM_RETURNCMD, pt.x, pt.y, hwnd, null);
    if (cmd == 0 or !stillOwns(surface, hwnd)) return true;
    const id = std.meta.intToEnum(banner_link.Id, @as(usize, @intCast(cmd))) catch return true;
    switch (banner_link.action(id)) {
        .open_with_system => openTerminalLink(surface, target, false),
        .copy => surface.setClipboard(.standard, &.{.{ .mime = "text/plain", .data = target }}, false) catch
            notify(surface, "Could not copy the link to the clipboard."),
        .open_in_side_pane => surface.openViewerSplitBeside(target, false),
        .open_in_new_window => {
            _ = surface.app.createWindow(.{ .viewer_open = .{
                .location = target,
                .origin_directory = if (surface.pwd) |p| (if (p.len > 0) p else null) else null,
            } }) catch {
                notify(surface, "Could not open a new window for the link.");
                return true;
            };
        },
        .focus_target, .reveal_in_explorer => {}, // not web rows
    }
    return true;
}
