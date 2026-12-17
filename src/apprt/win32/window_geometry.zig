//! Window geometry plane (T3466, a T1777 plane of Window.zig).
//!
//! Where the window's parts sit: the tab strip and caption metrics, the
//! layout and content client rects, the desk and grid rects and the card
//! insets inside them, the pane style and glass desk, and the remote
//! connection pill's mode, label width and refresh, with the Activity
//! monitor opener that names a remote machine. Moved verbatim out of
//! Window.zig; Window.zig aliases every function back under its Split
//! modules banner, so each `self.f(x)` call site is unchanged.

const Window = @import("Window.zig");

const std = @import("std");
const ActivityMonitor = @import("ActivityMonitor.zig");
const activity_borrow = @import("activity_borrow.zig");
const activity_machines = @import("activity_machines.zig");
const w32 = @import("win32.zig");
const pane_elevation = @import("pane_elevation.zig");
const PaneDesk = @import("PaneDesk.zig");
const desk_palette = @import("desk_palette.zig");
const chrome_glass = @import("chrome_glass.zig");
const tab_strip = @import("tab_strip_layout.zig");
const caption_layout = @import("caption_layout.zig");
const remote_pill = @import("remote_pill.zig");
const color_math = @import("color_math.zig");
const chrome_theme = @import("chrome_theme.zig");

const MAX_TABS = Window.MAX_TABS;
const RemoteMachine = Window.RemoteMachine;
const log = Window.log;

/// Returns the tab bar height in pixels, accounting for DPI scale.
/// Returns 0 if the tab bar is not visible.
pub fn tabBarHeight(self: *const Window) i32 {
    if (!self.tab_bar_visible) return 0;
    // From the layout module, not a second copy of the constant: `bar_h` is
    // derived from the icon-button square it has to hold (T232), so a local
    // `32.0 * scale` here would silently disagree with every rect the strip
    // lays out — and it did.
    return tab_strip.Metrics.init(self.scale).bar_h;
}

/// Width of the tab strip's "≡" menu button at a given DPI scale (T190).
/// Same square as the "+" beside it; the number itself lives with the rest
/// of the strip's geometry in `tab_strip_layout.zig` (T202).
pub fn menuButtonWidth(scale: f32) i32 {
    return tab_strip.Metrics.init(scale).btn_w;
}

/// `tab_strip_layout.Rect` as the `RECT` the GDI and hit-test paths want.
/// The two structs are field-for-field identical; the layout module declares
/// its own so it can stay free of OS imports and run in the none lane.
pub fn stripRect(r: tab_strip.Rect) w32.RECT {
    return .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
}

/// A stored `w32.RECT` back as the layout module's own `Rect`, so the hit
/// tests can ask it where the close button is instead of re-deriving it.
pub fn layoutRect(r: w32.RECT) tab_strip.Rect {
    return .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
}

/// Is this window drawing its own caption bar (T254)?
///
/// Three windows are not: the quick terminal (a `WS_POPUP` with no frame at
/// all), a `window-decoration = none` window (the user asked for no titlebar,
/// and giving them ours instead would be a worse answer than the OS's), and
/// any window whose style has lost `WS_CAPTION` at runtime — `setDecorations`
/// strips it, and a caption band painted into a borderless window would be a
/// 36 DIP bar hanging off the top of the terminal.
pub fn customCaption(self: *const Window) bool {
    if (self.is_quick_terminal) return false;
    if (self.app.config.@"window-decoration" == .none) return false;
    // Parked (T3193): the caption it will have on show is the shared
    // window's, and its grid is laid out under it.
    const hwnd = self.layoutHwnd() orelse return false;
    const style: u32 = @bitCast(w32.GetWindowLongW(hwnd, w32.GWL_STYLE));
    return (style & w32.WS_CAPTION) != 0;
}

/// Does the tab strip paint its own "≡" menu button (T260)?
///
/// Only on a window where nothing else hosts the menu. Since T234 a window
/// that draws its own caption carries a "…" button up there, so on those the
/// strip's "≡" is a SECOND control, one band away, opening the same menu —
/// which is the "undifferentiated cluster" complaint in a new place. It cannot
/// simply be deleted, because a `window-decoration = none` window (and, before
/// T234's rule, any caption-less one) has no caption to host the menu and the
/// strip is the only host it has; hence conditional rather than gone.
///
/// Dropping it also hands the tab run back one painted square and one group
/// gap, which is T235's direction — see `tab_strip_layout.runWidth`.
pub fn stripHasMenu(self: *const Window) bool {
    return !self.customCaption();
}

/// Right edge of the strip's travelling buttons, as published at the last
/// paint: the chevron's (T3768) when there is one, else the "+"'s. 0 before
/// the first paint.
pub fn stripButtonsRight(self: *const Window) i32 {
    return if (self.new_tab_menu_rect.right > self.new_tab_menu_rect.left)
        self.new_tab_menu_rect.right
    else
        self.new_tab_rect.right;
}

/// Does the caption band hold the tab run as well (T205)?
///
/// Every window that owns its caption and is showing a strip. That is the
/// merged row: one chrome row instead of two, which is what the reference
/// (Windows Terminal, Edge, Explorer) does and the only arrangement in which
/// the app's buttons and the window's buttons can be made to line up at all —
/// two rows owned by two layouts can only ever approximate each other, and the
/// approximation drifts with DPI.
///
/// At ONE tab there is no strip (T234), so the band is standalone and shows
/// the window title. A `window-decoration = none` window and the quick
/// terminal own no caption, so their strip stays where it was.
pub fn mergedChrome(self: *const Window) bool {
    return self.customCaption() and self.tab_bar_visible;
}

/// The caption band's metrics for this window's current mode.
pub fn captionMetrics(self: *const Window) caption_layout.Metrics {
    return caption_layout.Metrics.init(
        self.scale,
        if (self.mergedChrome()) .with_tabs else .standalone,
    );
}

/// Height of the caption band in physical pixels, or 0 when the OS still owns
/// the caption. From the layout module, never a second copy of the constant.
///
/// Merged this IS the strip's `bar_h` — the band and the strip are the same
/// row — which is why `chromeHeight` exists rather than callers adding this to
/// `tabBarHeight()`.
pub fn captionHeight(self: *const Window) i32 {
    if (!self.customCaption()) return 0;
    return self.captionMetrics().caption_h;
}

/// Total chrome above the terminal: the caption band plus, when it is a
/// separate row, the tab strip. ONE place, because "caption + strip" stops
/// being the answer the moment they are the same row (T205).
pub fn chromeHeight(self: *const Window) i32 {
    if (self.mergedChrome()) return self.captionHeight();
    return self.captionHeight() + self.tabBarHeight();
}

/// Client y where the tab strip begins: directly under the caption band, or
/// the top of the window when it shares that band (T205).
/// Every strip rect is still computed with its own top at 0 — the strip is a
/// self-contained coordinate space, and this is the one number that places it
/// (paint destination in, mouse coordinates out).
pub fn tabBarTop(self: *const Window) i32 {
    if (self.mergedChrome()) return 0;
    return self.captionHeight();
}

/// The client width handed to `tab_strip.layout` (T205).
///
/// Merged, the strip stops at the seam: `band_left + strip_pad_r` is exactly
/// the width at which a menu-less strip lands the "+"'s painted right edge ON
/// `band_left` (asserted in `caption_layout`'s "band_left is the seam" test),
/// so the run and the caption cluster meet on a painted edge and neither can
/// paint over the other. Unmerged it is simply the client width.
pub fn stripClientWidth(self: *const Window, client_w: i32) i32 {
    if (!self.mergedChrome()) return client_w;
    const l = self.captionLayout() orelse return client_w;
    return @max(l.band_left + tab_strip.Metrics.init(self.scale).strip_pad_r, 0);
}

/// Does the pane sidebar run up beside the tab strip (T1900)?
///
/// Mac's elevated style with glass panes (`placeTabBar`): the tabs start at
/// the sidebar's edge and the sidebar reaches up through the tab row, so it
/// runs the window's height. Only when the window is ONE surface - the
/// desk under the chrome (glass, T1886) - since nothing else could fill the
/// strip left of the tabs; and only on the merged row, the one place the
/// strip is (one tab is no strip, T234). A hero tab is on the desk as well
/// (T2104), so entering hero mode does not move the tabs.
pub fn sidebarBesideTabs(self: *const Window) bool {
    if (!self.mergedChrome() or !self.paneGlass()) return false;
    return self.paneSidebarMode() != .hidden;
}

/// Client x where the tab strip begins: the sidebar's edge when it runs up
/// beside the strip (T1900), else the window's left edge.
pub fn tabBarLeft(self: *const Window) i32 {
    if (!self.sidebarBesideTabs()) return 0;
    return self.paneSidebarColumnPx();
}

/// How far the sidebar's column reaches up past the grid's top, beside the
/// tab strip (T1900): the whole chrome row, or 0.
pub fn paneSidebarReachPx(self: *const Window) i32 {
    return if (self.sidebarBesideTabs()) self.chromeHeight() else 0;
}

/// The strip's clickable regions, in CLIENT coordinates (T231) — what
/// `+list --json` publishes so a test can ask the product where the "+" is
/// instead of re-deriving `tab_strip_layout` in PowerShell.
///
/// These are the rects the HIT TESTS read, not a fresh `layout()` call. That
/// is deliberate and is the whole guarantee: a re-layout here would need an
/// HDC and the tab font to measure the titles again, so it could answer with
/// geometry the window is not currently hit-testing — which is precisely the
/// class of drift publishing exists to end. `paintTabBar` stores them; a strip
/// that has not painted yet reports empty regions, which is exactly what its
/// hit tests currently do.
pub const StripRegions = struct {
    band: tab_strip.Rect,
    /// One per tab, `tab_count` long. Empty where the strip did not lay a tab
    /// out — the report turns an empty rect into a JSON `null`.
    tabs: [MAX_TABS]tab_strip.Rect = std.mem.zeroes([MAX_TABS]tab_strip.Rect),
    new_tab: tab_strip.Rect = .{},
    /// The shell-list chevron beside the "+" (T3768); empty when there is none.
    new_tab_menu: tab_strip.Rect = .{},
    menu: tab_strip.Rect = .{},
};

/// Null when this window shows no tab strip at all — there are no regions,
/// which is a different answer from "every region is empty".
pub fn stripRegions(self: *const Window) ?StripRegions {
    if (!self.tab_bar_visible) return null;
    const top = self.tabBarTop();
    var out: StripRegions = .{
        .band = tab_strip.contentBandAt(
            tab_strip.Metrics.init(self.scale),
            self.tabBarLeft(),
            self.stripClientWidth(self.clientWidth()),
            top,
        ),
        .new_tab = tab_strip.clientRect(layoutRect(self.new_tab_rect), top),
        .new_tab_menu = tab_strip.clientRect(layoutRect(self.new_tab_menu_rect), top),
        .menu = tab_strip.clientRect(layoutRect(self.menu_btn_rect), top),
    };
    for (0..@min(self.tab_count, MAX_TABS)) |i| {
        out.tabs[i] = tab_strip.clientRect(layoutRect(self.tab_rects[i]), top);
    }
    return out;
}

/// The client rect the layout works in (T2578): the one `WM_WINDOWPOSCHANGING`
/// is laying out for when it is set, else the window's own. False when there
/// is none to read. Any other HWND reads its own client rect.
pub fn layoutClientRect(self: *const Window, hwnd: w32.HWND, out: *w32.RECT) bool {
    if (self.pending_client) |pc| if (self.hwnd == hwnd) {
        out.* = pc;
        return true;
    };
    return w32.GetClientRect(hwnd, out) != 0;
}

/// The client area this controller lays its content out in: its own
/// window's, or - a PARKED workspace has none (T3193, Mac
/// `prepareParkedContent`) - the shared window's, so its terminals keep the
/// grid they will have on show rather than the park host's 1x1. Its own
/// chrome (caption, strip, sidebar column) is still taken off by the caller,
/// the way Mac lays a parked container out with the titlebar's inset. False
/// when there is no window to measure: a workspace parked before the shared
/// window loaded.
pub fn contentClientRect(self: *const Window, out: *w32.RECT) bool {
    if (self.hwnd) |hwnd| return self.layoutClientRect(hwnd, out);
    const shared = self.sharedWindowWhileParked() orelse return false;
    return shared.layoutClientRect(shared.hwnd.?, out);
}

/// The workspace on show, when this one is PARKED and it has the shared
/// window (T3193): whose HWND answers the questions a parked layout asks of
/// "its" window - client size, caption style. Null otherwise.
pub fn sharedWindowWhileParked(self: *const Window) ?*const Window {
    if (self.hwnd != null or !self.isParked()) return null;
    const shared = self.app.workspaces.active orelse return null;
    if (@as(*const Window, shared) == self or shared.hwnd == null) return null;
    return shared;
}

/// The HWND this controller lays out against: its own, or the shared
/// window's while parked (T3193). Never for painting or posting - only for
/// reading what the layout depends on - and the frame a session capture
/// records for a parked workspace (T3187).
pub fn layoutHwnd(self: *const Window) ?w32.HWND {
    if (self.hwnd) |h| return h;
    const shared = self.sharedWindowWhileParked() orelse return null;
    return shared.hwnd;
}

/// This window's client width in physical pixels, or 0 with no HWND.
pub fn clientWidth(self: *const Window) i32 {
    const hwnd = self.hwnd orelse return 0;
    var rc: w32.RECT = undefined;
    if (!self.layoutClientRect(hwnd, &rc)) return 0;
    return rc.right - rc.left;
}

/// Is a CLIENT y inside the tab strip's band?
pub fn inTabBar(self: *const Window, y: i32) bool {
    const top = self.tabBarTop();
    return y >= top and y < top + self.tabBarHeight();
}

/// A CLIENT y expressed in the strip's own coordinate space (its top at 0).
pub fn toStripY(self: *const Window, y: i32) i32 {
    return y - self.tabBarTop();
}

/// `SM_CYSIZEFRAME + SM_CXPADDEDBORDER` at THIS window's DPI: the thickness
/// of the resize edge the OS would have given us, which is what we hand back
/// to `HTTOP` now that the top border is client area.
pub fn sysFrameY(self: *const Window) i32 {
    const dpi: u32 = @intFromFloat(@round(self.scale * 96.0));
    return w32.GetSystemMetricsForDpi(w32.SM_CYSIZEFRAME, dpi) +
        w32.GetSystemMetricsForDpi(w32.SM_CXPADDEDBORDER, dpi);
}

/// Does this window show a remote connection pill (T367)?
///
/// Only a window with a `remote_dialed` transport does: a local window has no
/// machine to be connected to, and a session-persistence window recovers
/// through `agent_recovery` rather than this ladder, so a pill there would be
/// reporting on a link it does not own.
pub fn hasRemotePill(self: *const Window) bool {
    return self.remote_dialed != null;
}

/// This window's connection state as the pill presents it.
pub fn remotePillMode(self: *const Window) remote_pill.Mode {
    return remote_pill.modeFor(self.reconnect.ladder);
}

/// How this window's machine is NAMED to the user (T610), or empty when the
/// window has no machine record to name.
///
/// `RemoteMachine.displayName` and nothing else: it is the one derivation in
/// the app — the close confirmation speaks it, the pill's tooltip speaks it,
/// and now the pill itself does — so all three name the same box the same way.
/// A second, prettier derivation here is exactly the drift that makes a user
/// ask which of the two names is the real machine.
pub fn machineDisplayName(self: *const Window) []const u8 {
    const m = self.remote_machine orelse return "";
    return m.displayName();
}

/// Open the Activity Monitor for THIS window (T295/T610): a remote window gets
/// a panel riding its own connection, everything else gets Local.
///
/// The panel BORROWS that connection — the window owns it, and its session must
/// outlive the panel closing (`RemoteActivityMonitor.presentReusing`). The
/// source id is the window's machine identity, so a panel the chooser already
/// opened for the same machine is focused rather than duplicated.
///
/// It lives on the WINDOW rather than on a surface because two entry points now
/// reach it and only one of them has a surface: the command palette's "Activity
/// Monitor" (through `Surface.performCommand`) and a click on the connection
/// pill, which is caption chrome. One derivation of the source, so the two
/// cannot open two panels on one machine.
pub fn openActivityMonitor(self: *Window) void {
    const dialed = self.remote_dialed orelse return ActivityMonitor.openLocal(self);
    const machine = self.remote_machine orelse return ActivityMonitor.openLocal(self);

    var id_buf: [activity_borrow.max_id]u8 = undefined;
    const src = activityPanelSource(&id_buf, machine) orelse
        return ActivityMonitor.openLocal(self);

    ActivityMonitor.openReusing(self, .{ .remote = src }, dialed.conn());
}

/// How an Activity panel IDENTIFIES and NAMES a machine — one derivation for
/// both, and for both entry points (T1419).
///
/// The key is `activity_borrow.sourceId`, which is what the carousel derives
/// for this window's card (`activity_machines.refreshWindowMachines`) and what
/// `borrowFrom` matches on, so the panel the palette opens and the card the
/// carousel offers are the same registry entry. A relay window keys on its
/// DEVICE ID — the same string the chooser opens with — so the chooser's entry
/// point meets them there too.
///
/// The NAME is that same string rather than `machineDisplayName()`. T610 named
/// the panel with the display name and gave a direct-host box two names a click
/// apart: `Activity — 127.0.0.1` from the palette, `127.0.0.1:47913` once the
/// carousel had been through it, because a window-derived card has only the id
/// to label itself with. The id is also the only one of the two that can tell
/// two agents on one host apart, which is the question a process panel exists
/// to answer. The pill and the close confirmation keep the bare host on
/// purpose: what they answer is "which box did I type", and that is a different
/// question.
///
/// A RELAY machine is the exception (T1420): its id is a device id nobody
/// chose, and the window now knows the friendly name the directory gave it
/// (T1418), which is what the carousel's directory card is labeled with. So a
/// relay panel is titled by that name when the window has one — the same name
/// whichever entry point opened it — and by the device id only until a
/// listing names it (`activity_machines.adoptSourceNames` retitles it then).
///
/// Null when the identity does not fit `buf`, which the caller answers by
/// opening the Local panel rather than a mislabeled one.
pub fn activityPanelSource(buf: []u8, machine: RemoteMachine) ?ActivityMonitor.Remote {
    const id = activity_borrow.sourceId(buf, switch (machine) {
        .relay => |r| .{ .relay = r.device },
        .tcp => |t| .{ .tcp = .{ .host = t.host, .port = t.port } },
    }) orelse return null;
    return .{ .id = id, .name = switch (machine) {
        .relay => activity_machines.relayLabel(machine.displayName(), id),
        .tcp => id,
    } };
}

/// The pill's size for the caption's layout: zero when there is no pill, or
/// when the label has not been measured yet.
pub fn captionPill(self: *const Window) caption_layout.Pill {
    if (!self.hasRemotePill()) return .{};
    if (self.remote_pill_w <= 0) return .{};
    return .{
        .w = self.remote_pill_w,
        .h = remote_pill.Metrics.init(self.scale).h,
        // A button in every state, as long as there is a machine to act ON
        // (T610): connected it opens the Activity Monitor for that machine,
        // broken it re-dials. A window whose transport carries no machine
        // record can do neither, so its pill stays a status mark inside the
        // drag band rather than a control that answers a click with nothing.
        .interactive = remote_pill.isAction(self.remotePillMode()) or
            self.remote_machine != null,
    };
}

/// Re-measure the pill's label and, if its width or its words moved, repaint
/// the chrome.
///
/// The chrome and not just the caption: the pill's width decides `band_left`,
/// which is the seam the tab strip lays out against, so a pill that grew from
/// "Reconnect" to "Reconnecting… 3/5" moves the tab run too. One writer for
/// `remote_pill_w`, so no other path can leave the cached width describing a
/// label nobody is drawing.
pub fn refreshRemotePill(self: *Window) void {
    // Before the width check: the tip's attempt count moves on every rung, and
    // a label that kept its width is no reason for the bubble to go stale.
    self.pillTipRefresh();
    const want: i32 = blk: {
        if (!self.hasRemotePill()) break :blk 0;
        const m = remote_pill.Metrics.init(self.scale);
        const mode = self.remotePillMode();

        var buf: [remote_pill.label_cap]u8 = undefined;
        const parts = remote_pill.parts(&buf, self.reconnect.ladder, self.machineDisplayName());
        break :blk remote_pill.width(
            m,
            mode,
            self.measurePillLabel(parts.name),
            self.measurePillLabel(parts.status),
        );
    };
    // The WIDTH alone used to decide (T2894): a rename to a name that
    // measures the same - the relay directory's `adoptRelayNames` - changed
    // the words and kept the old ones on screen until something else
    // repainted the caption. So what the pill says is part of the key.
    const said: u64 = blk: {
        if (!self.hasRemotePill()) break :blk 0;
        var lbuf: [remote_pill.label_cap]u8 = undefined;
        const text = remote_pill.label(&lbuf, self.reconnect.ladder, self.machineDisplayName());
        break :blk std.hash.Wyhash.hash(@intFromEnum(self.remotePillMode()), text);
    };
    if (want == self.remote_pill_w and said == self.remote_pill_said) return;
    self.remote_pill_w = want;
    self.remote_pill_said = said;
    // The debug oracle for `test\win32\remote-pill.ps1` section 2 (T610). The
    // pill's LABEL is the one thing a pixel probe cannot read back — a name
    // rendered in the caption face at 100% is a handful of grey pixels — so the
    // string is logged where it is decided, the way the tab tooltip's is.
    var oracle: [remote_pill.label_cap]u8 = undefined;
    log.debug("remote pill mode={s} label={s} w={d}", .{
        @tagName(self.remotePillMode()),
        remote_pill.label(&oracle, self.reconnect.ladder, self.machineDisplayName()),
        want,
    });
    self.invalidateChrome();
}

/// GDI width of `text` in the pill's own font. 0 for an empty label, and 0
/// when there is no window or font to measure with — which reads to `width`
/// as "no label", i.e. the mark-only pill, rather than as a wrong number.
pub fn measurePillLabel(self: *const Window, text: []const u8) i32 {
    if (text.len == 0) return 0;
    const hwnd = self.hwnd orelse return 0;
    const font = self.pill_font orelse return 0;

    var wide: [remote_pill.label_cap]u16 = undefined;
    const n = std.unicode.utf8ToUtf16Le(&wide, text) catch return 0;
    if (n == 0) return 0;

    const hdc = w32.GetDC(hwnd) orelse return 0;
    defer _ = w32.ReleaseDC(hwnd, hdc);
    const old = w32.SelectObject(hdc, font);
    defer _ = w32.SelectObject(hdc, old);

    var size: w32.SIZE = undefined;
    if (w32.GetTextExtentPoint32W(hdc, &wide, @intCast(n), &size) == 0) return 0;
    return size.cx;
}

/// The caption band's layout for this window's current client width.
pub fn captionLayout(self: *const Window) ?caption_layout.Layout {
    if (!self.customCaption()) return null;
    const hwnd = self.hwnd orelse return null;
    var rect: w32.RECT = undefined;
    if (!self.layoutClientRect(hwnd, &rect)) return null;
    return caption_layout.layout(
        self.captionMetrics(),
        rect.right - rect.left,
        self.captionPill(),
    );
}

/// Returns the client rect available for the active surface, which is
/// the full client area minus the caption band and the tab bar height from
/// the top.
pub fn surfaceRect(self: *const Window) w32.RECT {
    var rect: w32.RECT = undefined;
    if (!self.contentClientRect(&rect)) {
        return .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
    }
    rect.top += self.chromeHeight();
    // The pane sidebar's column (T1828) is the grid's left neighbor, the way
    // the chrome is its top one: every layout, drop zone and hit test that
    // starts from this rect lays the grid out beside it, never under it.
    rect.left = @min(rect.left + self.paneSidebarColumnPx(), rect.right);
    return rect;
}

/// Ask for a repaint of the content area - the desk, the cards, the gaps -
/// through the paint cycle (T252's rule: a colour change is something to ask
/// for, not to paint behind the cycle's back).
pub fn invalidateContentArea(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    var r = self.deskRect();
    _ = w32.InvalidateRect(hwnd, &r, 0);
    // The sidebar paints its own slice of the desk (T1850), and a child
    // window is not repainted by its parent's invalidation.
    if (self.sidebar) |sb| sb.repaint();
}

/// What the elevated style's desk covers (T1850): the content area under the
/// chrome, the pane sidebar's column INCLUDED - Mac runs the gradient under
/// the sidebar, which then paints its own slice of this same desk.
/// `surfaceRect` is the part the grid may use; this is the part the desk does.
///
/// With glass panes it is the whole client area (T1886): Mac runs the
/// gradient up under a cleared titlebar, so the gradient is laid out over the
/// whole window and the caption band and tab strip paint their slice of it
/// (`glassChromeBand`) instead of the bar colour.
pub fn deskRect(self: *const Window) w32.RECT {
    const hwnd = self.hwnd orelse return .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
    var rect: w32.RECT = undefined;
    if (!self.layoutClientRect(hwnd, &rect)) {
        return .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
    }
    // T2578: while the panes are laid out ahead of a shrinking frame, the
    // strip they leave is still on screen until the frame catches up; the desk
    // covers it too, so a frame that misses the compose shows desk there
    // rather than flat background.
    if (self.pending_client != null) {
        var now: w32.RECT = undefined;
        if (w32.GetClientRect(hwnd, &now) != 0) {
            rect.right = @max(rect.right, now.right);
            rect.bottom = @max(rect.bottom, now.bottom);
        }
    }
    rect.top += self.deskTop();
    return rect;
}

/// Where the desk starts in the client area: under the chrome, or at the
/// very top when the chrome is glass over it (T1886).
pub fn deskTop(self: *const Window) i32 {
    return if (self.paneGlass()) 0 else self.chromeHeight();
}

/// The desk under the content area, for the pane sidebar to paint its slice
/// of (T1850): it starts at the sidebar's own top - below the chrome, or up
/// beside the tab strip (T1900) - wherever the desk itself starts (T1886). Null in the flat style,
/// where there is no desk.
pub fn deskBackdrop(self: *Window) ?PaneDesk.Backdrop {
    if (self.paneStyle() != .elevated) return null;
    const area = self.deskRect();
    const bg = self.app.config.background;
    const is_light = color_math.isLight(.{ .r = bg.r, .g = bg.g, .b = bg.b });
    const d = self.pane_desk.backdrop(area.right - area.left, area.bottom - area.top, is_light, self.desk_variant) orelse return null;
    return d.below(self.paneSidebarTop() - self.deskTop());
}

/// Fill `pixels` (`w` x `h`, top-down) with the desk under the chrome rows
/// starting at client row `y` - the glass title bar (T1886) - with the bar
/// laid over it only where the title would miss its 4.5:1 floor
/// (`chrome_glass`). False when the chrome is not glass, and the caller
/// paints the solid bar as before.
pub fn glassChromeBand(self: *Window, pixels: []u32, w: i32, h: i32, y: i32, pal: chrome_theme.Palette) bool {
    // A hero tab is on the desk too (T2104), so its bar is glass like any other.
    if (w <= 0 or h <= 0) return false;
    const g = self.glassDesk() orelse return false;
    const area = g.area;
    const d = g.desk;
    if (y < area.top) return false;
    _ = chrome_glass.fillBand(
        pixels,
        @intCast(w),
        @intCast(h),
        d.pixels,
        @intCast(d.w),
        @intCast(d.h),
        @intCast(y - area.top),
        pal.text,
        pal.bar,
    );
    return true;
}

/// The whole glass desk (T1886) and the client rect it is laid out over, or
/// null when the panes are not glass. The cached bitmap the desk paint blits,
/// so a painter that lays its own slice of it (the glass title bar, the hero
/// carousel's band) cannot disagree with the desk beside it.
pub fn glassDesk(self: *Window) ?struct { desk: PaneDesk.Backdrop, area: w32.RECT } {
    if (!self.paneGlass()) return null;
    const area = self.deskRect();
    const bg = self.app.config.background;
    const is_light = color_math.isLight(.{ .r = bg.r, .g = bg.g, .b = bg.b });
    const d = self.pane_desk.backdrop(area.right - area.left, area.bottom - area.top, is_light, self.desk_variant) orelse return null;
    return .{ .desk = d, .area = area };
}

/// Give the window its own gradient, or (null) the ocean back (T1832). Only
/// the desk changes: the cards and the terminals keep their colours. Re-persists
/// the layout, since the seed is what a restore brings back.
pub fn setDeskVariant(self: *Window, variant: ?desk_palette.Variant) void {
    if (std.meta.eql(self.desk_variant, variant)) return;
    self.desk_variant = variant;
    if (self.hwnd) |hwnd| _ = w32.InvalidateRect(hwnd, null, 0);
    if (self.sidebar) |sb| sb.repaint();
    // A glass pane's dim wash is a slice of the desk (T2086).
    if (self.paneGlass()) self.updateDimOverlays();
    self.app.markLayoutDirty();
}

/// Mac's `macos-pane-style`, read under the same key (T1831). The Quick
/// Terminal is one edge-to-edge pane dropped from a screen edge, with no
/// desk to raise it from, so it stays flat.
pub fn paneStyle(self: *const Window) pane_elevation.Style {
    if (self.is_quick_terminal) return .flat;
    return switch (self.app.config.@"macos-pane-style") {
        .elevated => .elevated,
        .flat => .flat,
    };
}

/// Mac's `macos-pane-glass` (T1833), read under the same key: in the
/// elevated style every pane is a glass sheet - the terminal's background at
/// `pane_elevation.GLASS_TINT` over the desk - rather than a solid card.
///
/// Off in a translucent window (`background-opacity` below 1): there the
/// desk is still opaque (T1852), so a glass pane would trade the desktop
/// showing through for the desk, and the panes keep the see-through
/// background T1787 gave them.
pub fn paneGlass(self: *const Window) bool {
    return self.paneStyle() == .elevated and
        self.app.config.@"macos-pane-glass" and
        !self.translucent;
}

/// The rect the split GRID is laid out in: the surface rect, inside the
/// elevated style's margin (T1831; Mac pads the whole grid by
/// `PaneElevation.margin`). Every walk of the split tree - placement, paint,
/// hit test, drag and the rearrange slots - starts here, never at
/// `surfaceRect`, or a band would be computed where no pane was put. Hero
/// mode lays out its own presentation from `heroRect`.
pub fn gridRect(self: *const Window) w32.RECT {
    var rect = self.surfaceRect();
    const m = pane_elevation.marginPx(self.paneStyle(), self.scale);
    if (rect.right - rect.left > 2 * m and rect.bottom - rect.top > 2 * m) {
        rect.left += m;
        rect.top += m;
        rect.right -= m;
        rect.bottom -= m;
    }
    return rect;
}

/// The rect hero mode lays its pane, divider and carousel out in: the grid's,
/// inside the elevated style's margin. Mac pads the whole content, hero
/// included, so an elevated hero sits on the desk whether its panes are
/// glass (a glass card, T2104, Mac 89848fd59) or solid (no card - Mac's
/// `HeroPaneView` raises one only on glass - with the desk round it, T2149).
/// The flat style has no margin, so its hero stays edge to edge.
pub fn heroRect(self: *const Window) w32.RECT {
    return self.gridRect();
}

/// A card's slot, shrunk to where its pane's child window goes: one rim
/// width inside, so the rim the window paints shows down every edge (T1831).
/// The identity in the flat style.
pub fn cardInner(self: *const Window, slot: w32.RECT) w32.RECT {
    const i = pane_elevation.childInsetPx(self.paneStyle(), self.scale);
    if (i == 0 or slot.right - slot.left <= 2 * i or slot.bottom - slot.top <= 2 * i) return slot;
    return .{ .left = slot.left + i, .top = slot.top + i, .right = slot.right - i, .bottom = slot.bottom - i };
}

test "T1419: an Activity panel names a machine by its identity, both entry points" {
    // The regression this locks: T610 named the panel `machineDisplayName()`,
    // which drops the port, while the carousel's card for the same window keeps
    // it — so one box answered to two names a click apart.
    var buf: [activity_borrow.max_id]u8 = undefined;

    const tcp: RemoteMachine = .{ .tcp = .{ .host = "127.0.0.1", .port = 47913 } };
    const src = activityPanelSource(&buf, tcp).?;
    try std.testing.expectEqualStrings("127.0.0.1:47913", src.id);
    // The name is the id, NOT the display name — and the two really do differ
    // here, so this is a live check rather than a tautology.
    try std.testing.expectEqualStrings(src.id, src.name);
    try std.testing.expectEqualStrings("127.0.0.1", tcp.displayName());

    // Same key the carousel derives for that window's card, so the palette
    // entry and the carousel meet at ONE registry entry.
    var other: [activity_borrow.max_id]u8 = undefined;
    try std.testing.expectEqualStrings(
        activity_borrow.sourceId(&other, .{
            .tcp = .{ .host = "127.0.0.1", .port = 47913 },
        }).?,
        src.id,
    );

    // A relay machine is KEYED by its device id under both derivations, which
    // is what the chooser opens with. With nothing naming it yet, the id is
    // also its name.
    const relay: RemoteMachine = .{ .relay = .{ .base = "https://relay", .device = "dev-abc" } };
    const rsrc = activityPanelSource(&buf, relay).?;
    try std.testing.expectEqualStrings("dev-abc", rsrc.id);
    try std.testing.expectEqualStrings("dev-abc", rsrc.name);

    // An identity that does not fit is refused rather than truncated: the
    // caller opens the Local panel instead of a mislabeled remote one.
    var small: [4]u8 = undefined;
    try std.testing.expect(activityPanelSource(&small, tcp) == null);
}

test "T1420: a relay window's Activity panel is titled by the machine's friendly name" {
    var buf: [activity_borrow.max_id]u8 = undefined;

    // The window knows the name the directory gave the machine (T1418): the
    // panel takes it, so the palette entry and the carousel's directory card
    // (labeled by that same name) title the panel alike.
    const named: RemoteMachine = .{ .relay = .{
        .base = "https://relay",
        .device = "dev-abc",
        .name = "Studio PC",
    } };
    const src = activityPanelSource(&buf, named).?;
    try std.testing.expectEqualStrings("dev-abc", src.id);
    try std.testing.expectEqualStrings("Studio PC", src.name);
    const as_source: ActivityMonitor.Source = .{ .remote = src };
    try std.testing.expectEqualStrings("Studio PC", as_source.label());

    // A name too long for the panel's buffer is not clipped: the id stands in.
    const long = "x" ** (ActivityMonitor.max_source_label + 1);
    const too_long: RemoteMachine = .{ .relay = .{
        .base = "https://relay",
        .device = "dev-abc",
        .name = long,
    } };
    try std.testing.expectEqualStrings("dev-abc", activityPanelSource(&buf, too_long).?.name);

    // A direct host is untouched: still its host:port identity (T1419).
    const tcp: RemoteMachine = .{ .tcp = .{ .host = "box", .port = 7 } };
    try std.testing.expectEqualStrings("box:7", activityPanelSource(&buf, tcp).?.name);
}
