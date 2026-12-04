//! Every `SetTimer` id armed on `App.msg_hwnd`, in ONE place (T608).
//!
//! `msg_hwnd` is the app's single hidden message-only window, so every timer
//! on it shares one id space: `SetTimer` with an (hwnd, id) pair that already
//! exists REPLACES the existing timer, and `KillTimer` kills whichever one is
//! there. Two features that pick the same number therefore cancel each other,
//! silently and only when both happen to be live at once.
//!
//! That is exactly what happened: the quick-terminal slide animation and the
//! update balloon's icon-cleanup timer were both id 3, declared in two
//! different files with nothing comparing them. An update notification arriving
//! mid-slide re-armed the id at 10s and stalled the animation, and the
//! cleanup's own tick was then routed to `onAnimationTick`, so the tray icon
//! outlived its balloon.
//!
//! The ids used to be declared across three files. They live here now, and the
//! `comptime` block below fails the BUILD on a duplicate — so the next feature
//! that needs a timer cannot reintroduce the collision by picking a number
//! somebody else already took.
//!
//! Ids on other windows are a different space and do not belong here:
//! `ActivityMonitor` runs its sample timer on its own hwnd, so its id 1 is not
//! a collision with `quit` below.

/// Quit-after-last-window-closed delay (`App.quit_timer_state`).
pub const quit: usize = 1;

/// Icon cleanup for the desktop-notification balloon.
pub const notif_desktop: usize = 2;

/// Quick-terminal slide animation tick (`QuickTerminal.onAnimationTick`).
pub const quick_terminal_anim: usize = 3;

/// Debounced session-layout manifest write (T89f).
pub const layout_sync: usize = 4;

/// Local-agent link settle watch (T145).
pub const agent_watch: usize = 5;

/// Cross-machine reconnect ladder (T366).
pub const remote_reconnect: usize = 6;

/// In-place agent-recovery retry (T723).
pub const agent_retry: usize = 7;

/// Icon cleanup for the orphaned-session balloon (T534).
pub const notif_orphan: usize = 8;

/// Periodic long-unattached session check (T534).
pub const orphan_check: usize = 9;

/// Periodic session-layout refresh (T922).
pub const layout_refresh: usize = 10;

/// Deferred launch restore (T976).
pub const restore_retry: usize = 11;

/// Periodic "am I still the build that is on disk?" check (T1205).
pub const stale_build_check: usize = 12;

/// Icon cleanup for the stale-build balloon (T1205).
pub const notif_stale: usize = 13;

/// Periodic release-channel re-check (T1171).
pub const update_recheck: usize = 14;

/// Icon cleanup for the update-available balloon. Was id 3 until T608, where it
/// collided with `quick_terminal_anim` above.
pub const notif_update: usize = 15;

/// Icon cleanup for the "this app is older than its agent" balloon (T626).
pub const notif_app_outdated: usize = 16;

/// One-shot Debug-only manual update check, armed by GHOZTTY_UPDATE_MANUAL_MS
/// so the update-check acceptance script can drive the arm a user reaches
/// through the Help menu (T1563).
pub const update_manual: usize = 17;

/// Icon cleanup for the "closed and reopened for an update" balloon (T1208).
pub const notif_update_reopened: usize = 18;

/// The soonest `undo-timeout` deadline of a parked pane/tab close (T1825).
pub const close_undo: usize = 19;

/// The periodic "is now a good moment to install the staged update?" check
/// (T1934). Repeating; see `update_auto_apply.zig`.
pub const update_auto_apply: usize = 20;

/// The coalesced refresh of every all-windows pane sidebar (T1935).
pub const pane_scopes: usize = 21;

/// Who can see each window, and is the app in low-power mode (T1951): a
/// repeating poll, because neither occlusion nor a DWM cloak has a message.
pub const visibility: usize = 22;

/// One-shot: quit for a launch of another build that asked to take over
/// (T1070, `App.scheduleHandoffQuit`). Deferred so the IPC reply leaves first.
pub const handoff_quit: usize = 23;

/// One-shot: the deferred startup window's grace period (T2162,
/// `startup_window.zig`). Armed only when `initial-window = false`.
pub const startup_fallback: usize = 24;

/// The frame clock's legacy cadence, `GHOZTTY_FRAME_CLOCK=settimer` (T2365):
/// the old 16 ms WM_TIMER, kept so a harness can measure the clock it
/// replaced through the same dispatch.
pub const frame_clock_settimer: usize = 25;

/// The frame clock's measurement probe, `GHOZTTY_FRAME_CLOCK_PROBE` (T2365):
/// a one-shot start delay, then a subscriber whose tick does nothing, so a
/// harness can read the clock's own cadence apart from any animation's cost.
pub const frame_clock_probe_start: usize = 26;
pub const frame_clock_probe: usize = 27;

/// One-shot per tick: build the next window of a paced launch restore (T1163,
/// `restore_pacing.zig`). Armed only while windows remain to build.
pub const paced_restore: usize = 28;

/// Icon cleanup for the "closed unexpectedly and reopened" balloon (T2862).
pub const notif_crash_reopened: usize = 29;

/// One-shot retry of a deferred `+close --force` (T2938) whose window still had
/// a dialog's modal loop on the stack when the posted close came round.
pub const force_close_retry: usize = 30;

/// One-shot re-check of an agent that said it was replacing itself (T3253,
/// `App.armHandoffOverdueCheck`): if the same build is still running when it
/// fires, the stand-down is overdue and the waiting-update row comes up.
pub const handoff_overdue: usize = 31;

/// 500 ms poll for the session ids newly recorded relay windows are still
/// missing (T3352, `App.armRelaySidCapture`); stops itself within 30 s.
pub const relay_sid: usize = 32;

/// One-shot debounce after a loaded config file changed on disk (T4071,
/// `App.reloadConfigIfChangedOnDisk`): an editor's save is several
/// notifications, and the reload waits for them to stop.
pub const config_reload: usize = 33;

// Fail the build if two ids above are equal. Every `pub const … : usize` in
// this file is a timer id and is compared against every other one, so a new
// entry is covered by adding it — there is no second list to keep in step.
comptime {
    const decls = @typeInfo(@This()).@"struct".decls;
    for (decls, 0..) |a, i| {
        const av = @field(@This(), a.name);
        if (@TypeOf(av) != usize) continue;
        for (decls[i + 1 ..]) |b| {
            const bv = @field(@This(), b.name);
            if (@TypeOf(bv) != usize) continue;
            if (av == bv) @compileError(
                "duplicate App.msg_hwnd timer id: " ++ a.name ++ " and " ++ b.name,
            );
        }
    }
}

test "msg_hwnd timer ids are unique" {
    // The comptime block above is the real gate; this is the readable failure
    // for anyone running the lane rather than the build, and it also proves the
    // registry is reachable from the test lane at all.
    const std = @import("std");
    const decls = @typeInfo(@This()).@"struct".decls;
    var seen: [64]bool = @splat(false);
    inline for (decls) |d| {
        const v = @field(@This(), d.name);
        if (@TypeOf(v) == usize) {
            try std.testing.expect(v < seen.len);
            try std.testing.expect(!seen[v]);
            seen[v] = true;
        }
    }
}
