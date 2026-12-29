//! "Is this one of our windows the ACTIVE one?" — the single reading of
//! activation the win32 apprt is allowed to make (T215).
//!
//! The obvious way to ask is `GetForegroundWindow`, and every site that used
//! to ask it that way was silently always-false on a **background desktop**:
//! one created with `CreateDesktopW` (which is how the acceptance harness runs
//! the GUI without stealing the user's foreground), and equally a locked
//! workstation, a UAC secure desktop or a disconnected RDP session. There is
//! no foreground window at all on such a desktop — the API returns null for
//! every window on it — so a guard written that way stops guarding and starts
//! answering "no", forever, with no error anywhere.
//!
//! T211 found the first instance (`App.performDeferredFocus` dropped every
//! queued focus assert, so keyboard focus could not move between panes at
//! all). T223 then found the way NOT to fix it: waving the guard through
//! unconditionally off the input desktop restored the entire T105 focus
//! live-lock there, 43 focus flips in 3 s. The lesson that module docs exist
//! to keep: `GetForegroundWindow` was a **proxy** for a question that still
//! has an answer off the input desktop, so the fix is to find the proxy that
//! survives — not to conclude the question is moot.
//!
//! That proxy is `GetActiveWindow`, which is scoped to the calling thread's
//! message queue rather than to the input desktop. Every window this app
//! owns lives on the one GUI thread, so off the input desktop it still names
//! exactly one of ours.
//!
//! Two decisions come out of it, and they differ only in what "nothing known"
//! means:
//!
//!   - `isActive` — the *reporting* reading: is this window the one the user
//!     is working in? Used by `+list --json`'s `focused` field, by the IPC
//!     default target, and by the viewer's TOC emphasis. (It also gated the
//!     viewer's nav-bar hover reveal until T1185 removed the peek; the bar is
//!     part of the pane's frame now and consults nothing.)
//!     Unknown ⇒ **false**: never claim focus we cannot prove.
//!   - `shouldForwardFocus` — the *deferred-assert* reading (T211/T223): may
//!     this queued `WM_APP_SETFOCUS` still fire? Unknown ⇒ **true**, because
//!     dropping every assert leaves keyboard focus unable to move at all,
//!     which is the failure T211 was fixed to prevent.
//!
//! On the input desktop both are byte-identical to what shipped before:
//! `foreground == window`, nothing else consulted. That is deliberate — the
//! interactive path is the one the T105 fix was measured on, and this module
//! changes only the desktop where the old answer carried no information.
//!
//! No OS imports, so it unit-tests in the `none` lane (the
//! `split_geometry.zig` pattern); the windowing half is `w32.activation()`
//! in `win32.zig`, which fills the struct by calling the OS.

const std = @import("std");
const testing = std.testing;

/// What the caller measured about activation at this moment. Window handles
/// are carried as their integer values (`@intFromPtr`) so this stays free of
/// win32 bindings; **0 means "no such window"**, which is what a null
/// `GetForegroundWindow`/`GetActiveWindow` answers with.
pub const Activation = struct {
    /// Whether this process's GUI thread runs on the desktop the user sees.
    on_input_desktop: bool,

    /// `GetForegroundWindow()`. Always 0 off the input desktop.
    foreground: usize,

    /// `GetActiveWindow()` on the GUI thread. Queue-scoped, so it still names
    /// one of our windows off the input desktop.
    active: usize,
};

/// True when `window` is the window activation currently sits on.
///
/// Callers that report or paint state ask this one. A `window` of 0 (an
/// unrealized window, or a failed `GetAncestor`) is never active.
pub fn isActive(a: Activation, window: usize) bool {
    if (window == 0) return false;
    if (a.on_input_desktop) return a.foreground == window;
    return a.active == window;
}

/// True when a deferred `WM_APP_SETFOCUS` aimed at `window` may still fire —
/// i.e. activation has not moved off it since the assert was queued.
///
/// Same proxy as `isActive`, opposite default: off the input desktop with no
/// active window at all, the query told us nothing, and forwarding is the
/// safe answer (T211). On the input desktop a null foreground is a real
/// answer — a transient state, e.g. the window being destroyed — and is not
/// treated as unknown.
pub fn shouldForwardFocus(a: Activation, window: usize) bool {
    if (window == 0) return false;
    if (a.on_input_desktop) return a.foreground == window;
    if (a.active == 0) return true;
    return a.active == window;
}

/// A queued top-level activation forward may restore its old child only while
/// keyboard focus is still on that top-level window. A later click that focused
/// another child wins; explicit pane requests use `shouldForwardFocus` instead.
pub fn shouldRestoreFocus(a: Activation, window: usize, focus: usize) bool {
    return focus != 0 and focus == window and shouldForwardFocus(a, window);
}

/// The remembered answer to "is the GUI thread on the input desktop?" (T3274).
///
/// The THREAD's desktop is fixed for the app's life, but the INPUT desktop is
/// not: the lock screen, a UAC prompt and an RDP reconnect all switch it. A
/// cache that kept its first answer forever kept a wrong one whenever that
/// first query landed mid-switch - and an interactive app stuck on `false`
/// reads activation from `GetActiveWindow`, so `shouldForwardFocus` waves a
/// deferred focus assert through while another app holds the foreground.
///
/// So the answer is held for `ttl_ms` and then asked again, and a session
/// change (lock, unlock, connect) drops it at once. The query is a handful of
/// syscalls; once a second is nothing next to the paints that ask.
pub const InputDesktopCache = struct {
    value: ?bool = null,
    at_ms: u64 = 0,

    pub const ttl_ms: u64 = 1000;

    /// The remembered answer if it is still fresh at `now_ms`, else null
    /// (ask the OS and `store` what it said). A clock that went backwards
    /// counts as stale.
    pub fn get(self: InputDesktopCache, now_ms: u64) ?bool {
        const v = self.value orelse return null;
        if (now_ms < self.at_ms) return null;
        if (now_ms - self.at_ms >= ttl_ms) return null;
        return v;
    }

    pub fn store(self: *InputDesktopCache, v: bool, now_ms: u64) void {
        self.value = v;
        self.at_ms = now_ms;
    }

    /// The input desktop may have switched (a session change): forget.
    pub fn invalidate(self: *InputDesktopCache) void {
        self.value = null;
    }
};

test "T3274: a first answer taken mid-switch does not outlive the switch" {
    var c: InputDesktopCache = .{};
    // Nothing known yet: the caller must ask.
    try testing.expectEqual(@as(?bool, null), c.get(5_000));
    // The first query landed while the lock screen was up.
    c.store(false, 5_000);
    try testing.expectEqual(@as(?bool, false), c.get(5_000));
    try testing.expectEqual(@as(?bool, false), c.get(5_000 + InputDesktopCache.ttl_ms - 1));
    // A second later it is asked again, and the fresh answer replaces it.
    try testing.expectEqual(@as(?bool, null), c.get(5_000 + InputDesktopCache.ttl_ms));
    c.store(true, 6_000);
    try testing.expectEqual(@as(?bool, true), c.get(6_500));
}

test "T3274: a session change forgets the answer at once" {
    var c: InputDesktopCache = .{};
    c.store(true, 1_000);
    c.invalidate();
    try testing.expectEqual(@as(?bool, null), c.get(1_001));
}

test "T3274: a clock that went backwards reads as stale, never as fresh forever" {
    var c: InputDesktopCache = .{};
    c.store(false, 10_000);
    try testing.expectEqual(@as(?bool, null), c.get(9_000));
}

/// Whether a window is the one IN USE (T2909, Mac `WindowInUse.animates`,
/// main 68a8344f0): the window activation sits on, and one that can be seen.
/// Work that only matters to the eye - the busy light circling a working
/// pane, the sidebar's busy sheen - runs there and nowhere else; every other
/// window holds that motion still (the light at the top, the sheen off), so
/// every window of ours holds still while another app is in use. State never
/// pauses: activity, the sidebar's busy marks and the taskbar progress are
/// tracked for every window as always, and a window brought forward shows
/// them at once.
///
/// `activated` is the window's own WM_ACTIVATE answer rather than a query of
/// `isActive`: the message arrives mid-transition, while the foreground and
/// active-window queries can still name the window that is losing it, and it
/// is exact on a background desktop as well. `hidden` is the visibility poll's
/// verdict (`occlusion.zig`: covered, cloaked, minimized, session locked) or a
/// minimized window.
pub fn inUse(activated: bool, hidden: bool) bool {
    return activated and !hidden;
}

test "T2909: only the activated window that can be seen is in use" {
    try testing.expect(inUse(true, false));
    // Active but covered or minimized: nobody sees it turn.
    try testing.expect(!inUse(true, true));
    // On screen but another window (or another app) is in use.
    try testing.expect(!inUse(false, false));
    try testing.expect(!inUse(false, true));
}

const root: usize = 0x1000;
const other: usize = 0x2000;

test "isActive: on the input desktop, foreground alone decides" {
    try testing.expect(isActive(.{
        .on_input_desktop = true,
        .foreground = root,
        .active = other,
    }, root));
    try testing.expect(!isActive(.{
        .on_input_desktop = true,
        .foreground = other,
        .active = root,
    }, root));
    // No foreground window at all still means "not ours" on the input
    // desktop, exactly as the pre-T215 comparison did.
    try testing.expect(!isActive(.{
        .on_input_desktop = true,
        .foreground = 0,
        .active = root,
    }, root));
}

test "isActive: off the input desktop, the queue-scoped active window decides" {
    // Foreground is always null off the input desktop and carries no
    // information there, so it must not change the answer either way.
    try testing.expect(isActive(.{
        .on_input_desktop = false,
        .foreground = 0,
        .active = root,
    }, root));
    try testing.expect(!isActive(.{
        .on_input_desktop = false,
        .foreground = 0,
        .active = other,
    }, root));
    try testing.expect(isActive(.{
        .on_input_desktop = false,
        .foreground = other,
        .active = root,
    }, root));
}

test "isActive: nothing known never claims focus" {
    // The reporting reading's default: `+list --json` must not mark a window
    // focused on the strength of a query that answered nothing.
    try testing.expect(!isActive(.{
        .on_input_desktop = false,
        .foreground = 0,
        .active = 0,
    }, root));
}

test "isActive: an unrealized window is never active" {
    try testing.expect(!isActive(.{
        .on_input_desktop = true,
        .foreground = 0,
        .active = 0,
    }, 0));
    // Not even when the OS reports no active window either — 0 == 0 must not
    // read as a match.
    try testing.expect(!isActive(.{
        .on_input_desktop = false,
        .foreground = 0,
        .active = 0,
    }, 0));
}

test "shouldForwardFocus: input desktop forwards only to the foreground window" {
    try testing.expect(shouldForwardFocus(.{
        .on_input_desktop = true,
        .foreground = root,
        .active = root,
    }, root));
    try testing.expect(!shouldForwardFocus(.{
        .on_input_desktop = true,
        .foreground = other,
        .active = root,
    }, root));
    // No foreground window at all still means "not ours" on the input
    // desktop (a transient state there, e.g. the window being destroyed).
    try testing.expect(!shouldForwardFocus(.{
        .on_input_desktop = true,
        .foreground = 0,
        .active = root,
    }, root));
    // The active window is not consulted on the input desktop: foreground
    // alone decides, exactly as it did before T223.
    try testing.expect(shouldForwardFocus(.{
        .on_input_desktop = true,
        .foreground = root,
        .active = other,
    }, root));
    try testing.expect(shouldForwardFocus(.{
        .on_input_desktop = true,
        .foreground = root,
        .active = 0,
    }, root));
}

test "shouldForwardFocus: background desktop guards on the active window" {
    try testing.expect(shouldForwardFocus(.{
        .on_input_desktop = false,
        .foreground = 0,
        .active = root,
    }, root));
    try testing.expect(shouldForwardFocus(.{
        .on_input_desktop = false,
        .foreground = other,
        .active = root,
    }, root));
    // The stale assert of a window that is no longer this thread's active
    // window is dropped — that steal is the T105 restore ping-pong.
    try testing.expect(!shouldForwardFocus(.{
        .on_input_desktop = false,
        .foreground = 0,
        .active = other,
    }, root));
    try testing.expect(!shouldForwardFocus(.{
        .on_input_desktop = false,
        .foreground = root,
        .active = other,
    }, root));
}

test "shouldForwardFocus: background desktop with no active window still forwards" {
    // Nothing known about activation: forward, because dropping every assert
    // would leave keyboard focus unable to move at all (T211). This is the
    // one place the two readings deliberately disagree.
    const a: Activation = .{
        .on_input_desktop = false,
        .foreground = 0,
        .active = 0,
    };
    try testing.expect(shouldForwardFocus(a, root));
    try testing.expect(!isActive(a, root));
}

test "T4657: queued activation restore must not override newer child focus" {
    const a: Activation = .{
        .on_input_desktop = true,
        .foreground = root,
        .active = root,
    };
    const viewer_child: usize = 0x1001;
    // The existing activation-only check accepts the stale restore even after
    // the click has moved keyboard focus to another child of this root.
    try testing.expect(!shouldRestoreFocus(a, root, viewer_child));
    try testing.expect(!shouldRestoreFocus(a, root, 0));
    try testing.expect(shouldRestoreFocus(a, root, root));
    // Explicit pane requests retain their activation-only guard.
    try testing.expect(shouldForwardFocus(a, root));
}

test "T4657: queued restore still obeys activation on both desktops" {
    const foreground_elsewhere: Activation = .{
        .on_input_desktop = true,
        .foreground = other,
        .active = root,
    };
    try testing.expect(!shouldRestoreFocus(foreground_elsewhere, root, root));
    const background_active_elsewhere: Activation = .{
        .on_input_desktop = false,
        .foreground = 0,
        .active = other,
    };
    try testing.expect(!shouldRestoreFocus(background_active_elsewhere, root, root));
    const background_active_here: Activation = .{
        .on_input_desktop = false,
        .foreground = 0,
        .active = root,
    };
    try testing.expect(shouldRestoreFocus(background_active_here, root, root));
    try testing.expect(!shouldRestoreFocus(background_active_here, root, 0));
    // The unknown-active fallback and explicit requests keep their old policy.
    const background_unknown: Activation = .{
        .on_input_desktop = false,
        .foreground = 0,
        .active = 0,
    };
    try testing.expect(shouldRestoreFocus(background_unknown, root, root));
    try testing.expect(shouldForwardFocus(background_unknown, root));
    try testing.expect(!shouldRestoreFocus(background_unknown, 0, 0));
}

/// Why a window just became active (T3272), for the one log line WM_ACTIVATE
/// writes so a reported focus steal names its trigger after the fact.
///
/// `state` is WM_ACTIVATE's LOWORD(wParam): 0 = WA_INACTIVE, 1 = WA_ACTIVE
/// (keyboard, Alt+Tab, the taskbar, or a program call such as
/// SetForegroundWindow), 2 = WA_CLICKACTIVE (a mouse click). `button_down` is
/// whether any mouse button is held as the message is handled.
///
/// The case the log exists to catch is `.program_no_button`: activation that
/// was not a click while no button was held. A hover that activates the
/// window, which no code path of ours does (the T3272 audit), would land
/// there, as would Alt+Tab or a taskbar click. The surrounding log lines and
/// the user's account then tell those apart.
pub const ActivationCause = enum {
    inactive,
    click,
    program_button_held,
    program_no_button,
};

pub fn activationCause(state: u16, button_down: bool) ActivationCause {
    return switch (state) {
        0 => .inactive,
        2 => .click,
        else => if (button_down) .program_button_held else .program_no_button,
    };
}

test "activationCause: WM_ACTIVATE states map to the cause the log names (T3272)" {
    try testing.expectEqual(ActivationCause.inactive, activationCause(0, false));
    try testing.expectEqual(ActivationCause.inactive, activationCause(0, true));
    try testing.expectEqual(ActivationCause.click, activationCause(2, false));
    try testing.expectEqual(ActivationCause.click, activationCause(2, true));
    try testing.expectEqual(ActivationCause.program_button_held, activationCause(1, true));
    try testing.expectEqual(ActivationCause.program_no_button, activationCause(1, false));
    // An unknown future state is never reported as a click.
    try testing.expectEqual(ActivationCause.program_no_button, activationCause(7, false));
}
