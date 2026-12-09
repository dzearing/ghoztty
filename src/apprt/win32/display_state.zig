//! Is the monitor asleep? (T4240)
//!
//! With the display off nobody can see a pane, and drawing one is worse than
//! wasted: every present is occluded, and the NVIDIA GL driver's present
//! thread spin-waits on the device state while the renderer's `glFinish`
//! spin-waits on it in turn. T3116 measured the same release binary at 54.6%
//! CPU on a resize with the display lit and 343% with it asleep, at ~3 frames
//! a second. So a dark display is treated exactly like a locked session
//! (`App.onSessionChange`): every window stops presenting, and the first frame
//! after the display wakes is the catch-up.
//!
//! The app's message window subscribes to `GUID_CONSOLE_DISPLAY_STATE` (the
//! same setting `test\win32\lib\UserPresence.ps1`'s `Get-DisplayState` reads);
//! Windows answers with the current state at once and then on every change,
//! as `WM_POWERBROADCAST` / `PBT_POWERSETTINGCHANGE`. A DIMMED display is
//! still showing the panes, so only OFF hides them.

const std = @import("std");
const w32 = @import("win32.zig");

const log = std.log.scoped(.display_state);

pub const WM_POWERBROADCAST: u32 = 0x0218;
pub const PBT_POWERSETTINGCHANGE: usize = 0x8013;
const DEVICE_NOTIFY_WINDOW_HANDLE: u32 = 0;

/// GUID_CONSOLE_DISPLAY_STATE {6FE69556-704A-47A0-8F24-C28D936FDA47}.
pub const GUID_CONSOLE_DISPLAY_STATE: w32.GUID = .{
    .Data1 = 0x6FE69556,
    .Data2 = 0x704A,
    .Data3 = 0x47A0,
    .Data4 = .{ 0x8F, 0x24, 0xC2, 0x8D, 0x93, 0x6F, 0xDA, 0x47 },
};

pub const State = enum(u32) { off = 0, on = 1, dimmed = 2 };

extern "user32" fn RegisterPowerSettingNotification(h: w32.HANDLE, guid: *const w32.GUID, flags: u32) callconv(.winapi) ?*anyopaque;
extern "user32" fn UnregisterPowerSettingNotification(h: *anyopaque) callconv(.winapi) i32;

/// `POWERBROADCAST_SETTING` (winuser.h): the setting's GUID, then the length
/// of its data, then the data itself - here one DWORD.
const PowerBroadcastSetting = extern struct {
    power_setting: w32.GUID,
    data_length: u32,
    data: [1]u8,
};

pub const ignore_env = "GHOZTTY_IGNORE_DISPLAY_STATE";

/// The registration, kept for `unregister`; null when it failed or before
/// `register`.
var registration: ?*anyopaque = null;

/// Ask Windows to tell `hwnd` whenever the display turns off, on or dims. A
/// failure is logged and otherwise ignored: the app then draws as it always
/// did, dark display or not.
pub fn register(hwnd: w32.HWND) void {
    if (registration != null) return;
    // The acceptance harnesses run apps on a hidden test desktop that must
    // paint whatever the user's monitor is doing, so test isolation sets this
    // (test\win32\lib\Isolation.ps1); perf-baseline clears it to measure the
    // real dark-display cost.
    if (std.process.hasNonEmptyEnvVarConstant(ignore_env)) {
        log.info("{s} set: drawing whatever the display state", .{ignore_env});
        return;
    }
    registration = RegisterPowerSettingNotification(@ptrCast(hwnd), &GUID_CONSOLE_DISPLAY_STATE, DEVICE_NOTIFY_WINDOW_HANDLE);
    if (registration == null) log.warn("RegisterPowerSettingNotification failed err={}", .{w32.GetLastError()});
}

pub fn unregister() void {
    const r = registration orelse return;
    _ = UnregisterPowerSettingNotification(r);
    registration = null;
}

/// The display state a `WM_POWERBROADCAST` carries, or null when it is some
/// other power event or setting (or a value this does not know).
pub fn fromMessage(wparam: usize, lparam: isize) ?State {
    if (wparam != PBT_POWERSETTINGCHANGE or lparam == 0) return null;
    const s: *const PowerBroadcastSetting = @ptrFromInt(@as(usize, @bitCast(lparam)));
    return parse(s);
}

fn parse(s: *const PowerBroadcastSetting) ?State {
    if (!std.mem.eql(u8, std.mem.asBytes(&s.power_setting), std.mem.asBytes(&GUID_CONSOLE_DISPLAY_STATE))) return null;
    if (s.data_length < 4) return null;
    const bytes: [*]const u8 = @ptrCast(&s.data);
    return std.meta.intToEnum(State, std.mem.readInt(u32, bytes[0..4], .little)) catch null;
}

/// Whether a display in `state` hides every window. Dimmed still shows them.
pub fn hides(state: State) bool {
    return state == .off;
}

test "T4240: only a display that is OFF hides the windows; dimmed still shows them" {
    try std.testing.expect(hides(.off));
    try std.testing.expect(!hides(.on));
    try std.testing.expect(!hides(.dimmed));
}

test "T4240: the display state is read from PBT_POWERSETTINGCHANGE for the console display setting only" {
    const t = std.testing;
    // Laid out the way Windows delivers it: GUID, DataLength, then the DWORD
    // straight after - contiguous bytes, not a struct with padding.
    var raw: [24]u8 align(8) = [_]u8{0} ** 24;
    @memcpy(raw[0..16], std.mem.asBytes(&GUID_CONSOLE_DISPLAY_STATE));
    std.mem.writeInt(u32, raw[16..20], 4, .little);
    const lp: isize = @bitCast(@intFromPtr(&raw));
    try t.expectEqual(@as(?State, .off), fromMessage(PBT_POWERSETTINGCHANGE, lp));
    std.mem.writeInt(u32, raw[20..24], 1, .little);
    try t.expectEqual(@as(?State, .on), fromMessage(PBT_POWERSETTINGCHANGE, lp));
    std.mem.writeInt(u32, raw[20..24], 2, .little);
    try t.expectEqual(@as(?State, .dimmed), fromMessage(PBT_POWERSETTINGCHANGE, lp));
    // A value it does not know is not guessed at.
    std.mem.writeInt(u32, raw[20..24], 7, .little);
    try t.expectEqual(@as(?State, null), fromMessage(PBT_POWERSETTINGCHANGE, lp));
    std.mem.writeInt(u32, raw[20..24], 0, .little);
    // Another power event (PBT_APMRESUMEAUTOMATIC) is not a display change.
    try t.expectEqual(@as(?State, null), fromMessage(0x12, lp));
    // Nor is another setting's change.
    raw[0] ^= 1;
    try t.expectEqual(@as(?State, null), fromMessage(PBT_POWERSETTINGCHANGE, lp));
    raw[0] ^= 1;
    try t.expectEqual(@as(?State, .off), fromMessage(PBT_POWERSETTINGCHANGE, lp));
    // A short payload is refused rather than over-read.
    std.mem.writeInt(u32, raw[16..20], 1, .little);
    try t.expectEqual(@as(?State, null), fromMessage(PBT_POWERSETTINGCHANGE, lp));
    try t.expectEqual(@as(?State, null), fromMessage(PBT_POWERSETTINGCHANGE, 0));
}
