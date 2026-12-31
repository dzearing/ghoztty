//! Vendored from InsipidPoint/ghostty-windows (MIT, same license as upstream
//! Ghostty) and adapted for the Ghoztty fork (branding, fork apprt actions).
//! Win32 Surface. Each Surface corresponds to one HWND (window) and
//! owns an OpenGL (WGL) context for rendering.
const Surface = @This();
const terminal_link = @import("terminal_link.zig");
pub const openTerminalLink = terminal_link.openTerminalLink;

const std = @import("std");
const Allocator = std.mem.Allocator;
const apprt = @import("../../apprt.zig");
const configpkg = @import("../../config.zig");
const surface_sticky = @import("surface_sticky.zig");
const input = @import("../../input.zig");
const terminal = @import("../../terminal/main.zig");
const termio = @import("../../termio.zig");
const CoreSurface = @import("../../Surface.zig");
const rendererpkg = @import("../../renderer.zig");
const desk_palette = @import("desk_palette.zig");
const backdrop_pool = @import("backdrop_pool.zig");
const kitty_key_bridge = @import("kitty_key_bridge.zig");
const pane_elevation = @import("pane_elevation.zig");
const shadow_layer = @import("shadow_layer.zig");
const tree_shadow_keep = @import("tree_shadow_keep.zig");
const PaneDesk = @import("PaneDesk.zig");
const sheet_workers = @import("sheet_workers.zig");
const internal_os = @import("../../os/main.zig");
const remote_connection = @import("../../remote/connection.zig");
const agent_setup = @import("../../cli/agent_setup.zig");
const gl_loader = @import("../../renderer/gl_loader.zig");
const gl_robust = @import("../../renderer/gl_robust.zig");

const App = @import("App.zig");
const AgentIntegration = @import("AgentIntegration.zig");
const AgentIntegrationsDialog = @import("AgentIntegrationsDialog.zig");
const WhatsNewWindow = @import("WhatsNewWindow.zig");
const crash_auto_send = @import("crash_auto_send.zig");
const ActivityMonitor = @import("ActivityMonitor.zig");
const ConfirmDialog = @import("ConfirmDialog.zig");
const PaneView = @import("PaneView.zig");
const RefCount = @import("pane_refcount.zig").RefCount;
const RenameDialog = @import("RenameDialog.zig");
const ViewerPane = @import("ViewerPane.zig");
const Window = @import("Window.zig");
const WindowPresenter = @import("WindowPresenter.zig");
const chrome_comp = @import("chrome_comp.zig");
const pane_floor = @import("pane_floor.zig");
const w32 = @import("win32.zig");
const drag_perf = @import("drag_perf.zig");
const lab_plant = @import("lab_plant.zig");
const resize_paint = @import("resize_paint.zig");
const resize_burst = @import("resize_burst.zig");
const resize_content = @import("resize_content.zig");
const pane_layer = @import("pane_layer.zig");
const pane_pool = @import("pane_pool.zig");
const clipboard_open = @import("clipboard_open.zig");
const utf16_text = @import("utf16_text.zig");
const Scrollbar = @import("Scrollbar.zig").Scrollbar;
const window_broadcast = @import("window_broadcast.zig");
const DimOverlay = @import("DimOverlay.zig").DimOverlay;
const BellBorder = @import("BellBorder.zig").BellBorder;
const comp_overlay = @import("../../renderer/comp_overlay.zig");
const comp_tree = @import("../../renderer/comp_tree.zig");
const comp_drag = @import("comp_drag.zig");
const pane_stack_slide = @import("pane_stack_slide.zig");
const gl_comp_present = @import("../../renderer/gl_comp_present.zig");
const BannerOverlay = @import("BannerOverlay.zig").BannerOverlay;
const ReadonlyBadge = @import("ReadonlyBadge.zig").ReadonlyBadge;
const KeyStateIndicator = @import("KeyStateIndicator.zig").KeyStateIndicator;
const key_state = @import("key_state.zig");
const translate_policy = @import("translate_policy.zig");
const window_chord = @import("window_chord.zig");
const banner_layout = @import("banner_layout.zig");
const context_menu = @import("context_menu.zig");
const restart_shell = @import("restart_shell.zig");
const pane_restart = @import("pane_restart.zig");
const menu_activation = @import("menu_activation.zig");
const commands = @import("commands.zig");
const menu_label = @import("menu_label.zig");
const type_ramp = @import("type_ramp.zig");
const pane_id_mod = @import("../ipc/pane_id.zig");
const palette_jump = @import("palette_jump.zig");
const palette_order = @import("palette_order.zig");
const tab_tooltip = @import("tab_tooltip.zig");
const brush_cache = @import("brush_cache.zig");
const panel_theme = @import("panel_theme.zig");
const system_colors = @import("system_colors.zig");
const IpcHandlers = @import("IpcHandlers.zig");
const SettingsWindow = @import("SettingsWindow.zig");
const settings_controls = @import("settings_controls.zig");
const ProcessTree = @import("ProcessTree.zig");
const clipboard_image = @import("clipboard_image.zig");
const claude_image_paste = @import("claude_image_paste.zig");
const path_paste = @import("path_paste.zig");
const ClaudeKeybinding = @import("ClaudeKeybinding.zig");
const session_disconnect = @import("session_disconnect.zig");
const provenance = @import("provenance.zig");
const about_links = @import("about_links.zig");
const open_url_seam = @import("open_url_seam.zig");
const about_rows = @import("about_rows.zig");
const color_math = @import("color_math.zig");
const hero_snap_schedule = @import("hero_snap_schedule.zig");
const gl_pixel_format = @import("gl_pixel_format.zig");
const frame_pacing = @import("frame_pacing.zig");
const pace_cap = @import("../../renderer/pace.zig");
const build_config = @import("../../build_config.zig");
const busy_light = @import("busy_light.zig");

const log = std.log.scoped(.win32);

/// The Win32 window handle.
hwnd: ?w32.HWND = null,

/// Device context for the window (with CS_OWNDC, this persists for the
/// lifetime of the window).
hdc: ?w32.HDC = null,

/// WGL OpenGL rendering context.
hglrc: ?w32.HGLRC = null,

/// Current client area dimensions in pixels.
width: u32 = 800,
height: u32 = 600,

/// DPI scale factor (DPI / 96.0).
scale: f32 = 1.0,

/// The parent App.
app: *App,

/// The parent Window that contains this Surface as a tab.
parent_window: *Window = undefined,

/// This pane's stable, ghoztty-owned identity (T113): the docs/claude/cli.md "Pane
/// identity" UUID, exported to the pane's processes as `$GHOZTTY_PANE_ID`,
/// reported as the `+list --json` leaf `id`, and accepted directly by every
/// `--target`/`--name`. Filled by `init` — either generated fresh or taken
/// from the session-layout manifest on restore, so the value the shell was
/// baked with keeps addressing the same pane across app relaunch, re-attach,
/// and agent RELAUNCH. Never null after `init`; read it via `paneId()`.
pane_id: pane_id_mod.Buf = undefined,

/// The shell this pane was opened ON by an explicit choice (T3755): the spec a
/// "… with Shell" pick, Restart Pane with Shell, `--shell=<spec>` with no
/// command, or a restored leaf named (`pwsh`, `cmd.exe`, `wsl:Ubuntu`, a path).
/// Empty for a pane on the default shell or running a command. The session
/// layout records it, so a pane whose session is gone comes back on its own
/// shell instead of the default one. Read it via `shellSpec()`.
/// 256 bytes: the restart queue's bound (`pane_restart.Pending.spec`), so
/// every spec a picker can hand over fits.
shell_spec_buf: [256]u8 = undefined,
shell_spec_len: usize = 0,

/// The core terminal surface. Initialized by init() after creating
/// the window and WGL context. Manages fonts, renderer, PTY, and IO.
core_surface: CoreSurface = undefined,

/// Whether core_surface has been fully initialized. Win32 messages
/// (WM_SETFOCUS, WM_SIZE, etc.) can arrive during init before
/// core_surface is ready — handlers must check this flag.
core_surface_ready: bool = false,

/// The visibility last forwarded to the core (`setVisible`, T1951); null until
/// the first one. The renderer starts out visible.
reported_visible: ?bool = null,

/// The pace last forwarded to the core (`setPace`, T3761). The renderer
/// starts out at full pace.
reported_pace: pace_cap.Pace = .full,

/// The pane is hidden in a way nothing reads its render targets through: its
/// WINDOW is hidden - minimized, cloaked, covered, or parked by a close-undo
/// (T2474) - its TAB went behind another (T2975, `Window.showTabIndex`), or a
/// zoom is drawn over it or it is stashed (T3104, `PaneView.hideReleasing`).
/// A stack card its strip face carries is not. Set before the visibility it
/// forwards, read on the renderer thread when that visibility arrives: only
/// such a pane gives back its render targets. Hero mode's carousel never
/// needs this left clear - it keeps every leaf of its own tab renderer-visible
/// (`Window` hero layout) and captures only the active tab.
window_hidden: std.atomic.Value(bool) = .init(false),

/// The user answered **Disconnect** for this pane (T1390): the window closes
/// but its agent session must stay alive and resumable, so every later
/// CLOSE-on-free marking is refused. See `session_disconnect.DetachPin` for the
/// ordering problem this exists to solve.
detach_pin: session_disconnect.DetachPin = .{},

/// The last progress report (OSC 9;4) a program in this pane sent, and
/// when (T1899): the pane draws it as its own busy light or percentage line,
/// and a report not renewed for `busy_light.EXPIRE_MS` is dropped the way
/// Mac drops it. Null when nothing is in progress.
progress: ?busy_light.Report = null,
progress_at_ms: i64 = 0,

/// Whether core_surface.init() completed successfully (ever).
/// Different from core_surface_ready which is cleared during shutdown.
core_surface_initialized: bool = false,

/// Buffered high surrogate from WM_CHAR for supplementary plane characters.
/// Win32 delivers codepoints > U+FFFF as two WM_CHAR messages (surrogate pair).
high_surrogate: u16 = 0,

/// Bitmask of currently-pressed mouse buttons (left=1, right=2,
/// middle=4). Used so SetCapture/ReleaseCapture only run on the
/// 0→nonzero and nonzero→0 transitions; without this, a right-click
/// in the middle of a left-button drag would call SetCapture again
/// (replacing capture) and the next button-up would release prematurely.
mouse_button_mask: u3 = 0,

/// Last cursor position this surface saw in a mouse MESSAGE, in client
/// coordinates. `getCursorPos` falls back to it when `GetCursorPos` fails,
/// which it does whenever the calling thread's desktop is not the input
/// desktop — a locked workstation, the secure desktop, a disconnected RDP
/// session, or (T216) an acceptance run on a background test desktop. Before
/// this the failure propagated out of `mouseButtonCallback` and killed the
/// whole click: the right-click context menu never opened, because the
/// apprt only shows it when the core returns "unconsumed".
///
/// A message-derived position is not a downgrade: it is queue-synchronized
/// with the event being handled, whereas `GetCursorPos` reports where the
/// pointer is *now*, which may already have moved on.
last_cursor_client: ?w32.POINT = null,
button_pos: ?apprt.CursorPos = null,
link_leave_tracked: bool = false,

/// Whether an IME composition session is active. When true, handleKeyEvent
/// skips VK_PROCESSKEY events (the IME is intercepting keys), and composed
/// text is extracted from WM_IME_COMPOSITION instead.
ime_composing: bool = false,

/// Set to true when handleKeyEvent produced text via ToUnicode. Any
/// subsequent WM_CHAR (from IME, SendInput Unicode/VK_PACKET, or
/// PostMessage) is then suppressed to avoid double input. Reset to false
/// when WM_CHAR arrives (whether suppressed or processed).
key_event_produced_text: bool = false,

/// Whether the user is actively dragging a window border/titlebar.
/// During live resize, handleResize blocks until the renderer draws
/// one frame at the new size (or a timeout expires), eliminating the
/// visual flicker from the DWM stretching stale content.
///
/// Set for a window-frame drag at WM_ENTERSIZEMOVE, and by the window for the
/// two other interactions that relayout panes live: a divider drag and a
/// banner expand/collapse (T1031). Those are not modal size loops, so nothing
/// used to put them on the synchronous-present path and every relayout tick
/// showed background before it showed text.
in_live_resize: bool = false,
/// The size a drag step left this pane at while `GHOZTTY_RESIZE_NO_CONTENT=empty`
/// skipped its resize (T2609, `resize_content.zig`); applied when the size
/// loop ends.
content_pending: ?[2]u32 = null,

/// The renderer thread has presented at least one frame into this window.
///
/// Read by `WM_ERASEBKGND` (T1031): once there are real pixels in the window,
/// filling the client with the flat background brush puts a visible blank
/// frame on screen ahead of the GL frame that is already on its way. Before
/// the first present there is nothing to preserve and the fill is correct.
/// Written from the renderer thread in `signalFrameDrawn`, read on the UI
/// thread, so it is atomic — a torn bool would only ever cost one extra fill,
/// but "only ever" is not a thing to guess about across threads.
has_presented_frame: std.atomic.Value(bool) = .init(false),

/// The client size of the LAST frame the renderer presented into this window,
/// packed `width << 32 | height` by `resize_paint.packSize` (T1476).
///
/// `has_presented_frame` answers "are there pixels", which is what the erase
/// rule needs. It cannot answer the question the resize wait actually asks —
/// "are there pixels AT THIS SIZE" — and that gap is the defect: the wait
/// resets the event and blocks for the next present, but a frame the renderer
/// was ALREADY drawing at the old size ends a moment later and signals, so the
/// wait returns having protected nothing. Written on the renderer thread after
/// the swap, read on the UI thread.
presented_size: std.atomic.Value(u64) = .init(0),

/// Bumped on every frame the renderer presents into this window (T2252). A
/// banner toggle's frozen copy stays up until this has stopped moving at the
/// new size, which is how "the terminal has redrawn" is told from "the
/// terminal has drawn once" (Mac `resizeOutOfSight`).
present_seq: std.atomic.Value(u32) = .init(0),

/// When each frame of this pane reached the screen, as intervals (T1737) -
/// the probe a smoothness claim is scored with, read by the debug-only
/// `frame-pacing` IPC action (`ipc_frame_pacing.zig`). Debug builds only: a
/// shipped build carries an empty struct and `markFrameShown` compiles the
/// recording out.
frame_pacing_probe: FramePacingProbe = .{},

/// Apply the NEXT resize to the grid at once instead of after the coalescing
/// window (T2252, Mac `flushNextResize`): a banner toggle resizes once, behind
/// a frozen copy, and waiting out the debounce only keeps the copy up longer.
/// GUI thread only; consumed by `handleResize`.
flush_next_resize: bool = false,

/// Whether this pane's window spans its banner band and carves it off its
/// own top (T2566): the composition path (`GHOZTTY_COMP_PRESENT`), read once
/// at init, because the present path itself is only decided on the
/// renderer's first frame, after the layout has placed the window.
spans_banner_band: bool = false,

/// The px the grid sits below the top of this pane's window (T2566): the
/// banner band when `spans_banner_band`, else 0. Written by the layout
/// (`bannerLayoutInset`, UI thread), read by the renderer for its size.
grid_band: std.atomic.Value(u32) = .init(0),

/// Whether this pane's window composes by per-pixel alpha right now
/// (`Window.translucent`, T2515), for the renderer: the composition present
/// builds its swap chain premultiplied for a translucent window and forces the
/// frame's alpha opaque while the window is toggled opaque. Written by
/// `Window.setTranslucent` and by every layout pass (`bannerLayoutInset`),
/// which also covers a pane moved into another window; read by the renderer.
window_translucent: std.atomic.Value(bool) = .init(false),

/// The band changed under a window the layout may leave the same size, so no
/// `WM_SIZE` would re-run the grid (T2566). UI thread; consumed by
/// `settleGridBand`.
grid_band_dirty: bool = false,

/// The size this surface is waiting to see presented — set by `handleResize`
/// before it blocks, read by the layout pass when the wait comes back. Only
/// meaningful on the UI thread, which is the only thread that touches it.
awaited_size: u64 = 0,

/// The pane is opening out of its strip, hidden while its card carries the
/// frame it draws (T2458), so a resize does not wait for that frame (T2940,
/// `resize_paint.Present.carried_hidden`). Set by the window's placement pass
/// before it moves the pane; UI thread only.
carried_hidden: bool = false,

/// Manual-reset event signaled by the renderer thread after presenting
/// a frame. The main thread waits on this during live resize to
/// synchronize rendering with the DWM compositor.
frame_event: ?w32.HANDLE = null,

/// T2666's swap hold (`GHOZTTY_RESIZE_BURST`): a frame drawn at exactly this
/// packed size is not swapped until `swap_release` is signaled, so the window
/// can release every pane's new-size frame in one burst right before the
/// frame change. 0 = no hold. Written by the UI thread (`armSwapHold`,
/// `releaseSwapHold`), read by the renderer before each swap (`holdSwap`).
swap_hold_size: std.atomic.Value(u64) = .init(0),

/// Manual-reset; signaled while nothing is held. See `swap_hold_size`.
swap_release: ?w32.HANDLE = null,

/// Bumped by the renderer after every swap (T2666), so the UI thread can see
/// the burst's released swaps go through.
swap_seq: std.atomic.Value(u32) = .init(0),

/// The packed size of the frame the renderer is holding right now (T2666),
/// 0 while it is not inside `holdSwap`'s wait. The UI thread's burst gathers
/// on it: a pane is ready to release once this equals `swap_hold_size`.
swap_waiting_size: std.atomic.Value(u64) = .init(0),

/// `GHOZTTY_PRESENT_LAG_MS`: hold this pane's "frame presented" signal back
/// this many milliseconds on the renderer thread (T1035), the way a
/// vsync-throttled compositor holds `SwapBuffers` until the next vblank. On
/// the hidden test desktop presents are not throttled, so the new-size frame
/// is routinely on screen before the layout pass even starts waiting and the
/// frame signal never decides anything; this puts the wait back in the state
/// the user's desktop is in, where it really blocks and the signal is what
/// ends it. Measurement knob only, clamped well inside the one-frame budget.
/// Read once beside `frame_event` and never written again, so the renderer
/// thread reads it without a race (unlike `parent_window`, which an adopt
/// can move).
present_lag_ms: u8 = 0,

/// Renderer frames that found this pane at a new size, counted for the frame
/// lab's planted `erase`/`stale` defects (T2383, `lab_plant.zig`). Renderer
/// thread only - each pane has exactly one - so it needs no atomic.
lab_resize_frames: u32 = 0,

/// Themed scrollbar (custom layered-popup overlay).
/// Created lazily after the surface HWND exists.
scrollbar: ?*Scrollbar = null,

/// Unfocused-split dim overlay (T74): a layered popup filled with
/// `unfocused-split-fill` shown over this pane while an unfocused split.
/// Created lazily on first dim (single-pane windows never pay for one).
/// Driven by Window.updateDimOverlays.
dim_overlay: ?*DimOverlay = null,

/// The `bell-features = border` frame (T1919), created on the first bell
/// that wants it. Driven by Window.updateBellBorders.
bell_border: ?*BellBorder = null,

/// Where this pane's renderer hands its composition tree to the window thread
/// when it presents through a swap chain (T2467), so overlays can be child
/// visuals of the pane instead of popups. Empty on the SwapBuffers path.
comp_overlay_slot: comp_overlay.Slot = .{},

/// The card shape on this pane's own root visual while a divider drag holds
/// its window region off (T2933, `Window.applyCardRegions`). Window thread.
drag_card_clip: comp_overlay.RootClip = .{},

/// Where this pane's renderer hands its composition surface handle to the
/// window thread when it presents into the WINDOW's tree (T2553,
/// `comp_tree.zig`), and the visual the window wrapped it in. The visual is
/// window-thread state: adopted on the generation in `tree_gen`, into the
/// host whose `Host.epoch` is `tree_epoch` (T4368).
comp_tree_slot: comp_tree.Slot = .{},
tree_visual: ?*anyopaque = null,
tree_gen: u64 = 0,
tree_epoch: u32 = 0,
/// The background floor under this pane's child window while it is on the
/// tree of a window with no redirection surface (T4436, `pane_floor.zig`).
tree_floor: ?pane_floor.Floor = null,
/// The card shape `Window.applyCardRegions` gives this pane's window
/// (T2570), carried onto the visual as its clip; and the rounded clip object
/// that goes with the visual once a shape has corners.
tree_shape: comp_tree.Shape = .{},
tree_clip: ?*anyopaque = null,
/// Where a stack glide has this pane right now, in the top-level window's
/// client pixels (T2571), while its child window stays put: the visual is
/// drawn here instead of over the window. Null off a glide.
tree_glide_at: ?w32.RECT = null,
/// `Window.placeLeaf` took it off a glide's placement: the visual follows
/// the window once the pass has moved it.
tree_glide_landing: bool = false,
/// The glide the compositor runs for this pane's visual (T2572): declared
/// once, and again only when the landing moves; while it runs, the visual is
/// not placed from the window's thread. Null off a declared glide.
tree_glide_decl: ?TreeGlide = null,
/// This pane's card shadow as a visual of its own under the desk's glow and
/// overlay (T2741), while the window composes the desk without it: the
/// layer `shadow_layer` rendered for `tree_shadow_key`, on the host built
/// `Host.epoch` `tree_shadow_epoch`, and its offset from the pane visual's
/// (`tree_shadow_d`, the desk's origin taken out) - which `panePlace` and
/// `paneGlide` carry, so the shadow moves in the pane's own commit.
tree_shadow: chrome_comp.ShadowVis = .{},
tree_shadow_key: ?shadow_layer.Key = null,
tree_shadow_epoch: u32 = 0,
tree_shadow_d: ?[2]f32 = null,
/// Its picture kept over a park, for the adoption to hang again (T4658).
tree_shadow_kept: tree_shadow_keep.Kept = .{},

/// Sticky pane banner (T35): overlay strip above the terminal content,
/// plus the raw markdown source (owned) so the editor can prefill it and
/// `+list --json` can report it. Both null while no banner is set.
banner_overlay: ?*BannerOverlay = null,
banner_text: ?[:0]u8 = null,
/// The banner is shown under the pane header (T4274, Mac
/// `SurfaceView.paneBannerShown`): with `macos-pane-header` on, a banner is
/// hidden until the header's (i) shows it. Per pane, kept across a cleared
/// banner and persisted in the session layout (`Leaf.banner_shown`).
banner_shown: bool = false,
/// The banner changed while hidden (T4274, Mac `paneBannerUnseen`): the (i)
/// wears a dot until showing it. A restored banner is no news.
banner_unseen: bool = false,

/// The last WP-D3 screen snapshot this pane recorded (T412), base64'd exactly
/// as the manifest carries it, plus the agent-stream offset it reflects. Owned
/// by the app allocator; replaced by every FULL layout capture and freed here.
///
/// It exists because dumping the screen is by far the most expensive part of a
/// layout sync — it takes `renderer_state.mutex`, which the IO thread holds
/// while feeding output, so eight busy panes measured **991 ms** on this box —
/// and most syncs do not need a fresh one. A window drag, a new tab, a rename:
/// the topology moved, the content did not. Those reuse this, and only the
/// T922 refresh (which deliberately waits for the panes to go quiet) and the
/// quit/shutdown flush pay for a re-dump. A pane with none yet — one created
/// since the last full capture — still captures fresh, so reuse can never mean
/// "restores blank".
last_snapshot: ?[]const u8 = null,
last_snapshot_offset: ?u64 = null,

/// When `last_snapshot` was taken (`std.time.milliTimestamp`), or 0 for never.
///
/// The bounded refresh round (T1311) spreads a forced capture across ticks, and
/// this is how it knows which panes it has already reached: a pane whose screen
/// was dumped after the round began is current, and re-dumping it would spend
/// the round's frame on a pane that owes nothing while the pane behind it keeps
/// waiting.
last_snapshot_ms: i64 = 0,

/// Read-only badge (T445): the corner card that marks this pane as
/// read-only. Created lazily the first time the mode is entered — a pane
/// that never goes read-only never pays for a popup — and kept afterwards,
/// hidden, because the mode is a toggle people flip more than once.
readonly_badge: ?*ReadonlyBadge = null,

/// Key-state pill (T446): which key tables this pane is inside, and which
/// keys of a multi-key sequence have been pressed so far. The MODEL is always
/// present (it is 700-odd bytes of fixed buffers and it has to be able to
/// record a `.key_table` activation before any window exists); the popup is
/// created lazily the first time there is something to show, so a pane that
/// never enters a sequence or a table never pays for one.
key_state_model: key_state.Model = .{},
key_state_indicator: ?*KeyStateIndicator = null,

/// Background tint (T67): explicit `--color`/`--split-color`/picker color,
/// or the parent's tint a split inherited unchanged (T2310). Null ⇒ config
/// background.
/// The Mac stores this as backgroundTintNSColor; `+list --json` reports it
/// additively as the pane's `background_tint`.
background_tint: ?color_math.Rgb = null,

/// The glass sheet this pane's renderer draws behind its text, and where the
/// desk area sits in the top-level's client (T4366), so the background fills
/// paint the sheet rather than the flat config colour. Null off glass. Set by
/// `Window.syncGlassBackdrops` on every desk paint.
glass_fill: ?GlassFill = null,

/// Reused pixels for a glass background fill (T4366): grow-only, freed in
/// `deinit`, so a drag's strip fills do not allocate on every tick.
fill_sheet_buf: []u32 = &.{},

/// The current mouse cursor. Cached so WM_SETCURSOR can restore it
/// (DefWindowProc resets the cursor to the class cursor on every
/// WM_SETCURSOR, so we must override it ourselves).
current_cursor: ?w32.HCURSOR = null,

/// The last title set via setTitle (owned copy), so getTitle and the IPC
/// `+list` tree can report a per-pane title. Null until the first set.
title: ?[:0]u8 = null,

/// The pane's working directory (owned copy), cached off the GUI thread's
/// hot path exactly like `title` — GTK caches the same action the same way
/// (`apprt/gtk/class/surface.zig` setPwd).
///
/// T111b: `+list` used to read this with `core_surface.pwd()`, which takes
/// that pane's `renderer_state.mutex`. Under a flood the IO thread holds
/// that mutex nearly continuously, so the liveness probe every automation
/// bar in this tracker is written against (`+list` answers) was the one
/// call that queued behind the flood. Core already pushes every change here
/// as a `.pwd` action, so the cache is not merely faster — it removes
/// `+list` from the contended path entirely.
///
/// Null until the first `.pwd` action or the first `+list` seeds it from
/// the terminal (the initial cwd is set by termio at startup and reported
/// through no action, so `+list` seeds it once and every later read is
/// lock-free). An EMPTY string is a real cached value — "this pane has no
/// working directory" — not an absent one; panes launched without a
/// working directory never get a terminal pwd, and treating that as
/// "not cached yet" put `+list` back on the pane's mutex on every call.
pwd: ?[:0]u8 = null,

/// True once this pane's shell has ACTUALLY reported its working directory
/// via OSC 7 (the `.pwd` action) — i.e. the shell tracks the user's `cd`s
/// live (pwsh via the T27 integration, bash/zsh, any OSC-7-emitting
/// program). False means `pwd` above is frozen at the starting directory
/// termio seeded (cmd.exe has no prompt hook and can never report), so
/// consumers that want the CURRENT directory must ask the OS for the shell
/// process's real cwd instead (`livePwd`, T185).
pwd_reported: bool = false,

/// Non-null while the user has manually set this pane's title ("Change
/// Pane Title…" prompt, T92). Holds the last terminal-reported title so
/// clearing the manual title restores it; while set, setTitle updates
/// this instead of `title` (Mac SurfaceView.titleFromTerminal parity).
title_from_terminal: ?[:0]u8 = null,

/// Activity state of this pane (`+set-state` IPC / OSC 7777). Aggregated
/// per-window (needs_input > busy > idle) into a title suffix.
activity_state: terminal.osc.Command.ActivityState = .idle,

/// The bell rang and nobody has looked since (Mac `SurfaceView.bell`): set by
/// `ring_bell` whatever `bell-features` says, cleared when the pane gains
/// focus or takes a key. A stashed pane's sidebar row shows it as a dot until
/// the pane is back on screen (T1843).
bell: bool = false,

/// When false, WM_SETCURSOR sets the cursor to null (invisible). The
/// core surface toggles this for typing-while-mouse-still etc.
mouse_visible: bool = true,

/// Search popup HWND (a small top-level window containing an Edit
/// control). Uses a popup instead of a child window because the
/// OpenGL viewport covers the entire client area and would paint
/// over a child control.
search_hwnd: ?w32.HWND = null,

/// The Edit control inside the search popup.
search_edit: ?w32.HWND = null,

/// Whether the search bar is currently visible.
search_active: bool = false,

/// A lone Alt press is pending: Alt went down with nothing else held, and
/// nothing has happened since. Releasing it opens the menu (T190) — the
/// classic Windows menu-bar activation. Any other key, or losing focus
/// (alt+tab), disarms it, so alt-as-a-modifier is untouched.
alt_menu_armed: bool = false,

/// Font handle for the search edit (must be deleted on cleanup).
search_font: ?*anyopaque = null,

/// Right-aligned STATIC control in the search popup showing the
/// "selected/total" match count (search_total / search_selected actions).
search_count_label: ?w32.HWND = null,

/// Small popup at the bottom-left of the surface showing the hovered URL
/// (mouse_over_link action), like a browser status bubble.
link_preview_hwnd: ?w32.HWND = null,

/// Font for the link preview popup (deleted on cleanup).
link_font: ?*anyopaque = null,

/// Last reported search match count and selected index (0-based), from
/// the search_total / search_selected apprt actions.
search_total: ?usize = null,
search_selected: ?usize = null,

/// Command palette popup HWND.
palette_hwnd: ?w32.HWND = null,
/// Edit control inside the command palette popup.
palette_edit: ?w32.HWND = null,
/// Font handle for the palette edit (must be deleted on cleanup).
palette_font: ?*anyopaque = null,
/// Cached paint-time font for the palette list (the ramp's body). The
/// edit control uses palette_font (`paletteInputRamp`); this is for FillRect/DrawText
/// in paintPalette. Cached so we don't allocate a new HFONT on every
/// keystroke-driven repaint.
palette_paint_font: ?*anyopaque = null,
/// The palette's two other paint fonts (T1754), cached and freed beside
/// `palette_paint_font`: body-strong for an emphasized row's title, caption
/// for the version badge beside it.
palette_emph_font: ?*anyopaque = null,
palette_badge_font: ?*anyopaque = null,
/// Whether the command palette is currently visible.
palette_active: bool = false,
/// Currently selected item in the filtered palette list.
palette_selected: u16 = 0,
/// Number of rows currently in the filtered list, section headers included.
palette_count: u16 = 0,
/// The rows of the filtered list, in display order: an entry index, or one
/// of the two `PALETTE_HEADER_*` sentinels for a section header (T891).
palette_filtered: [MAX_PALETTE_ROWS]u16 = undefined,
/// Arena holding the "Focus: <pane>" jump-entry snapshot (T555) — taken
/// each time the palette opens, freed when it closes. Null while closed.
palette_jump_arena: ?std.heap.ArenaAllocator = null,
/// The snapshotted jump entries, one per live pane across every window.
/// All slices are owned by `palette_jump_arena`.
palette_jump_entries: []const JumpEntry = &.{},
/// The palette's second step (T3751): set while it lists the installed
/// shells for a "… with Shell" command, null on the ordinary command list.
palette_shell_target: ?commands.ShellTarget = null,
/// The shell list that step shows, snapshotted when it opens; every slice is
/// owned by `palette_shell_arena`. Freed when the step ends.
palette_shell_arena: ?std.heap.ArenaAllocator = null,
palette_shell_entries: []const settings_controls.ShellEntry = &.{},

/// Remote-machine backend for this surface (remote-machines design §3.2),
/// or null for a local ConPTY surface. Set from `Overrides.remote` BEFORE
/// `core_surface.init` runs so `remoteBackend()` can branch the termio
/// backend construction. The connection is BORROWED — it is owned by the
/// parent Window (`Window.remote_dialed`), which tears it down only after
/// every surface riding on it has been deinitialized.
remote_conn: ?*remote_connection.Connection = null,

/// True ⇒ `remote_conn` is the LOCAL session-persistence agent (T89d), so
/// `remoteBackend()` returns `local_shell_integration = true` (inject shell
/// integration + GHOSTTY_* env, pin the session). False for a cross-machine
/// remote window. Set from `Overrides.Remote.local_agent` at init.
remote_is_local_agent: bool = false,

/// The REMOTE working directory / shell for the OPEN-new session, borrowed
/// from the IPC request arena for the duration of `core_surface.init` ONLY
/// (`termio.Remote.init` dupes them). Cleared right after init returns so
/// no dangling arena pointers outlive the request.
remote_working_directory: ?[]const u8 = null,
remote_shell: ?[]const u8 = null,

/// T468: the keep-alive invocation of the OPEN's `--command`, forwarded to the
/// agent as `OPEN.argv` so a `--command=` pane lands at a live shell instead of
/// "Process exited". Same borrow contract as `remote_shell` — the IPC request
/// arena owns it and `termio.Remote.init` dupes what it keeps.
remote_command_argv: ?[]const []const u8 = null,

/// Which family this pane's shell is - Windows or WSL (T3754). Decided once at
/// init from what the pane was launched with (an explicit argv, the agent
/// OPEN's shell, else the configured `command`), because the launch argv is
/// cleared right after init. A new pane inherits this one's folder only within
/// the same family (`shell_family.inherit`).
shell_family: apprt.ipc.shell_family.Family = .windows,

/// Config values this pane was opened with that the app config does not carry
/// (T1957). Every app-wide config push lays them back over the app config for
/// this pane (`App.pushConfigToSurfaces`), so a low-power switch or a reload
/// cannot clear a `--command` pane's `wait-after-command`.
sticky: surface_sticky.Sticky = .{},

/// Non-null ⇒ ATTACH to this existing agent session instead of OPENing a new
/// one (session re-attach restore, T89f2). Set from `Overrides.Remote.session_id`
/// at init; borrowed for the duration of `core_surface.init` ONLY (the same
/// lifetime contract as `remote_working_directory` — `termio.Remote.init` dupes
/// what it keeps and `remoteBackend()` is called exactly once, during init).
remote_session_id: ?[]const u8 = null,

/// WP-D3 fast re-attach (T109): the decoded screen repaint to paint on ATTACH
/// and the absolute stream offset it reflects. Same borrow contract as
/// `remote_working_directory` — valid for `core_surface.init` only, cleared
/// right after — because the restore override owns the decoded screen
/// only through construction (T4667). Null/0 ⇒ full-ring replay.
remote_restore_snapshot: ?[]const u8 = null,
remote_restore_offset: u64 = 0,

/// T422: this restored pane brought its OWN sticky banner back from the
/// manifest, so the session-interrupted notice must not take the slot. Set
/// from `Overrides.Remote.pane_banner_restored` at init and read once by
/// `remoteBackend()`; false for every non-restore path.
remote_pane_banner_restored: bool = false,

/// T1687: this restored leaf's session went to another pane in the same
/// restore pass (T1684), so it OPENs fresh and paints the restored-elsewhere
/// notice. Set from `Overrides.Remote.session_restored_elsewhere` at init and
/// read once by `remoteBackend()`; false for every other path.
remote_session_restored_elsewhere: bool = false,

/// Hero-mode thumbnail snapshot pipeline (T58 design / T59a). The renderer
/// thread captures its own presented frame (blit of the offscreen render
/// target — never an HWND capture, which can't see hidden panes) into
/// `snap_buffer` when `snap_requested` is set, then posts WM_APP_HERO_SNAP
/// to `snap_notify_hwnd`. The GUI thread copies the pixels into a DIB for
/// carousel painting. `snap_requested` is the renderer's one-atomic-load
/// fast path per frame when hero mode is inactive (T53 bar); everything
/// else is guarded by `snap_mutex`.
snap_mutex: std.Thread.Mutex = .{},
snap_requested: std.atomic.Value(bool) = .init(false),
/// How many thumbnail readbacks the renderer has STARTED (T2930). A capture's
/// cost to the renderer lands when it starts; it commits later, once the GPU
/// has the pixels, so the frame-pacing probe counts these, not `snap_seq`.
snap_started: std.atomic.Value(u32) = .init(0),
/// Requested thumbnail size in px (guarded by snap_mutex). The GUI thread
/// pre-sizes snap_buffer to w*h*4 so the renderer never allocates.
snap_req_w: u32 = 0,
snap_req_h: u32 = 0,
/// The capture must be a frame drawn at exactly snap_req_w x snap_req_h
/// (guarded; T2458): a blade opening carries the frame its hidden pane drew
/// at its new size, and a frame from before the resize, scaled, is not it.
snap_req_exact: bool = false,

/// How many times this pane has taken a new size (WM_SIZE; T2458): a blade
/// opening reads it to prove its terminal was resized only before the glide
/// showed any of it.
resizes: u32 = 0,
/// The terminal is held at its grid under a drag (T2459, `drag_hold.zig`):
/// the window still sizes with its card, the grid takes the size once the
/// hold is released.
resize_held: bool = false,
/// Top-level window to notify with WM_APP_HERO_SNAP (guarded).
snap_notify_hwnd: ?w32.HWND = null,
/// BGRA bottom-up pixels, snap_req_w * snap_req_h * 4 (guarded).
snap_buffer: []u8 = &.{},
/// The carousel heartbeat is capturing this pane over and over (T3144), so
/// `heroSnapPublish` keeps `snap_buffer` between captures instead of freeing
/// and re-allocating it every 150 ms. Set by `heroSnapTick`, cleared by
/// `releaseSnapshot` (hero mode ending, a glide landing). GUI thread only.
snap_repeating: bool = false,
/// Bumped on every completed capture (guarded). The GUI-side DIB cache
/// syncs only when this differs from snap_dib_seq.
snap_seq: u32 = 0,
/// GUI-thread-only DIB cache of the last published snapshot.
snap_dib: ?w32.HANDLE = null,
snap_dib_bits: ?[*]u8 = null,
snap_dib_w: i32 = 0,
snap_dib_h: i32 = 0,
snap_dib_seq: u32 = 0,

/// The pane window is a layered child with a surface of its own (T2499,
/// `pane_layer.zig`). GUI thread only.
own_layer: bool = false,

/// The window presenter path (T2610 step 3c, T2615): this pane's renderer
/// hands its frames to the window's presenter through this link instead of
/// swapping. Null on every other path. Made at init, retired by the renderer
/// thread as it exits (`OpenGL.presRetire`), freed in `deinit`.
present_link: ?*WindowPresenter.PaneLink = null,
/// On that path the context is current on this hidden popup, not on the
/// pane window, which has no pixel format (`WindowPresenter.createHelper`).
/// `hdc` is this window's DC then. The composition path (T2788) puts its
/// context on one too, with no `present_link`.
gl_helper: ?w32.HWND = null,
/// T2788: a composition-path pane fell back to SwapBuffers and moved its
/// context onto its own window (`adoptPaneDrawable`): `hdc` is the pane
/// window's DC from then on, and `helper_hdc` is the helper's, still held.
helper_hdc: ?w32.HDC = null,
/// GUI-thread-only: when the carousel heartbeat last asked this pane for a
/// thumbnail (T1423), or null for never. What `hero_snap_schedule` paces the
/// next request against. `captureContent` deliberately does not stamp it.
snap_tick_ms: ?i64 = null,

/// Reference count for SplitTree ownership. Starts at 0 because the owning
/// `PaneView` calls ref() to take initial ownership (before T90c the tree
/// held this reference directly; the counting is unchanged). Same tested
/// arithmetic as the PaneView above it — see `pane_refcount.zig` (T371).
ref_count: RefCount = .{},

/// The split-tree leaf that owns this surface (T90c), or null before the
/// wrapper exists / after the surface is orphaned. Lets the destroy paths
/// that only hold a `*Surface` name the leaf — see `deinit`'s `ipcForget`.
pane_view: ?*PaneView = null,

/// SplitTree view protocol: increment reference count.
pub fn ref(self: *Surface, alloc: Allocator) Allocator.Error!*Surface {
    _ = alloc;
    self.ref_count.retain();
    return self;
}

/// SplitTree view protocol: decrement reference count.
pub fn unref(self: *Surface, alloc: Allocator) void {
    if (!self.ref_count.release()) return;
    if (self.hwnd) |h| _ = w32.ShowWindow(h, w32.SW_HIDE);
    self.deinit();
    alloc.destroy(self);
}

/// SplitTree view protocol: identity comparison.
pub fn eql(self: *const Surface, other: *const Surface) bool {
    return self == other;
}

/// This pane's stable id (T113). Valid from the top of `init` onward.
/// Record a progress report (T1899) and let the window redraw the pane's
/// light. `remove` clears it.
pub fn setProgress(self: *Surface, report: busy_light.Report) void {
    self.progress = if (report.state == .remove) null else report;
    self.progress_at_ms = std.time.milliTimestamp();
    self.parent_window.syncBusyLights();
    // A report in force is work, so the pane's sidebar row sheens (T2279,
    // Mac `PaneView.isWorking`). Coalesced, and a no-op when the row's busy
    // state did not move.
    self.parent_window.scheduleSidebarSync();
}

/// The report still in force, or null once it has expired.
pub fn liveProgress(self: *const Surface, now_ms: i64) ?busy_light.Report {
    const r = self.progress orelse return null;
    if (now_ms - self.progress_at_ms >= busy_light.EXPIRE_MS) return null;
    return r;
}

/// Give the pane window back to its top-level's surface (T2499): a window
/// turning translucent must not keep an opaque layer over its panes. The
/// caller repaints, as `Window.setTranslucent` already does.
pub fn dropOwnLayer(self: *Surface) void {
    if (!self.own_layer) return;
    self.own_layer = false;
    const hwnd = self.hwnd orelse return;
    const ex = w32.GetWindowLongW(hwnd, w32.GWL_EXSTYLE);
    _ = w32.SetWindowLongW(hwnd, w32.GWL_EXSTYLE, ex & ~w32.WS_EX_LAYERED);
    log.info("terminal pane gave up its own layer: the window turned translucent", .{});
}

pub fn paneId(self: *const Surface) []const u8 {
    return &self.pane_id;
}

/// The shell this pane was explicitly opened on (T3755), or null for the
/// default shell. See `shell_spec_buf`.
pub fn shellSpec(self: *const Surface) ?[]const u8 {
    if (self.shell_spec_len == 0) return null;
    return self.shell_spec_buf[0..self.shell_spec_len];
}

/// Remember `spec` as this pane's shell. An empty or over-long spec is not
/// remembered (the pane then restores on the default shell, as before).
fn setShellSpec(self: *Surface, spec: []const u8) void {
    if (spec.len == 0 or spec.len > self.shell_spec_buf.len) {
        self.shell_spec_len = 0;
        return;
    }
    @memcpy(self.shell_spec_buf[0..spec.len], spec);
    self.shell_spec_len = spec.len;
}

/// Per-surface config overrides for IPC-driven creation (`+new-window
/// --command/--working-directory/--env`, `+split ...`). Consumed by the
/// next Surface.init through the parent Window's pending_surface_overrides
/// baton; the strings only need to outlive that (synchronous) init.
pub const Overrides = struct {
    /// argv to spawn, in the config `Command.direct` form. Direct (not
    /// `.shell`) because the Windows `.shell` path whitespace-splits with
    /// no quoting rules — a shell-wrapped command would be mangled.
    command_argv: ?[]const [:0]const u8 = null,
    working_directory: ?[]const u8 = null,
    env: []const EnvVar = &.{},

    /// The folder this pane opens in was asked for (`--working-directory`),
    /// even when it rides a WSL `--cd` rather than `working_directory` - so
    /// an explicit `~` is not mistaken for the default and replaced by the
    /// shell's own starting folder (T3770).
    folder_explicit: bool = false,

    /// The pane id to ADOPT instead of generating a fresh one (T113): the
    /// session-layout manifest's recorded id for the leaf this surface is
    /// restoring. The re-attached (or agent-RELAUNCHed) shell keeps the
    /// `$GHOZTTY_PANE_ID` it was baked with, so restore MUST hand the same
    /// value back or the pane stops answering to its own documented id.
    /// Borrowed for the consuming `Surface.init` only (copied into the
    /// surface's own buffer); ignored when malformed. Null ⇒ generate.
    pane_id: ?[]const u8 = null,

    /// The shell spec this pane is being opened ON (T3755), remembered as the
    /// surface's `shellSpec()` so the session layout can bring it back on the
    /// same shell. Set only for an interactive pane opened on an explicit
    /// shell (never alongside a command); null means the default shell.
    /// Borrowed for the consuming `Surface.init` only.
    shell_spec: ?[]const u8 = null,

    /// Remote-machine session (`+new-remote-window`): the surface is built
    /// with the `.remote` termio backend riding on this connection instead
    /// of a local ConPTY. All strings are REMOTE-native values forwarded
    /// verbatim in the agent OPEN (never wrapped by the local shell table —
    /// the agent applies its own shell's convention).
    remote: ?Remote = null,

    pub const EnvVar = apprt.ipc.args.EnvVar;

    pub const Remote = struct {
        /// Already dialed + handshake-complete. Owned by the parent Window
        /// (cross-machine) or by the App's `LocalAgent` (local persistence,
        /// `local_agent = true`).
        connection: *remote_connection.Connection,
        /// cwd ON THE REMOTE MACHINE, or null for the agent's default. For the
        /// LOCAL agent (`local_agent = true`) the agent IS this machine, so a
        /// local path is valid here.
        working_directory: ?[]const u8 = null,
        /// Shell ON THE REMOTE MACHINE, or null for the agent's default.
        shell: ?[]const u8 = null,
        /// Command to run instead of an interactive shell (runs through the
        /// resolved remote shell, agent-side). Null ⇒ interactive shell.
        command: ?[]const u8 = null,
        /// The LOCAL shell table's keep-alive invocation of `command`
        /// (`wrapShellCommandArgv`), exec'd verbatim by the agent instead of its
        /// own `<shell> /c <cmd>` synthesis (T468). Set ONLY alongside `command`
        /// and ONLY when `local_agent` — the agent is this machine there, so the
        /// local flavor table is the right one; a cross-machine agent must keep
        /// applying its own. Without it a `--command=` pane runs `cmd.exe /c`
        /// and dies the moment its command returns. `command` is still sent, as
        /// the session's human-readable label.
        command_argv: ?[]const []const u8 = null,
        /// True ⇒ this connection is the LOCAL session-persistence agent (same
        /// machine + same Ghoztty build), so the core injects ghoztty shell
        /// integration + the per-pane GHOSTTY_* env an exec pane would set, and
        /// pins the session against the idle-TTL reaper (T89d). The Windows
        /// analog of the Mac `Machine.isLocalMachine` signal. NEVER set for a
        /// cross-machine window.
        local_agent: bool = false,
        /// Non-null ⇒ ATTACH to this existing agent session id instead of
        /// OPENing a fresh one — session re-attach restore (T89f2). Borrowed;
        /// must outlive the consuming `Surface.init` (the manifest `Parsed`
        /// that owns it stays alive for the whole restore). Null ⇒ OPEN new.
        session_id: ?[]const u8 = null,

        /// WP-D3 fast re-attach (T109): the DECODED structured VT screen repaint
        /// the manifest recorded for this leaf, and the absolute agent-stream
        /// byte offset it reflects. The surface paints the snapshot on ATTACH
        /// and hands the offset to the agent as the ATTACH `last_byte_offset`,
        /// so only `(offset, S]` is replayed instead of the whole retained ring.
        /// Borrowed for the duration of the consuming `Surface.init` only
        /// (`termio.Remote.init` dupes it into the backend arena). Null/0 ⇒ the
        /// pre-T109 full-ring replay.
        restore_snapshot: ?[]const u8 = null,
        restore_offset: u64 = 0,

        /// T422: the restore is putting this pane's own sticky banner back
        /// (the manifest leaf carried one). The session-interrupted notice
        /// then keeps its in-stream copy but does NOT also claim the banner
        /// slot — a pane's own banner outranks a sentence that is identical
        /// in every pane. False ⇒ the slot is empty and the notice may use it.
        pane_banner_restored: bool = false,

        /// T1687: the restore pass refused this leaf its recorded session
        /// because another pane already took it (T1684). `session_id` is null
        /// (the pane OPENs a fresh shell) and the backend paints a notice
        /// saying why, instead of the pane passing for an ordinary new one.
        session_restored_elsewhere: bool = false,
    };
};

/// Initialize a new Surface, retrying once against a fallback OpenGL
/// implementation if the system one turns out to be below the renderer's
/// version floor (T1251).
///
/// The retry is a WHOLE new window rather than a second context on the same
/// one: a window's pixel format may be set exactly once, and a standalone GL
/// implementation chooses its own formats, so reusing the device context the
/// system driver already claimed is not a thing Windows allows. `initOnce`
/// unwinds completely on failure — the context, the DC and the window all go
/// back — so the second attempt starts from nothing, exactly as the first did.
///
/// When there is no fallback to try (the ordinary case today, and the case on
/// any machine where the fallback is not installed) the original error is
/// returned untouched and the T1249 startup dialog explains it.
pub fn init(
    self: *Surface,
    app: *App,
    parent: *Window,
    context: apprt.surface.NewSurfaceContext,
) !void {
    self.initOnce(app, parent, context) catch |err| {
        if (!gl_loader.shouldRetry(
            err,
            gl_loader.activeKind(),
            gl_loader.fallbackAvailable(),
        )) return err;

        if (!gl_loader.switchToFallback()) return err;

        log.warn(
            "the display's OpenGL is below what the renderer needs ({}); " ++
                "retrying with the fallback implementation",
            .{err},
        );
        try self.initOnce(app, parent, context);
    };
}

/// Close the resize-sync pair (`frame_event`, `swap_release`) and clear the
/// fields, so a second call is a no-op. Shared by `deinit` and `initOnce`'s
/// failure path (T2999).
fn closeSyncEvents(frame_event: *?w32.HANDLE, swap_release: *?w32.HANDLE) void {
    if (frame_event.*) |event| {
        _ = w32.CloseHandle(event);
        frame_event.* = null;
    }
    if (swap_release.*) |event| {
        _ = w32.CloseHandle(event);
        swap_release.* = null;
    }
}

test "a failed pane init gives back both resize-sync events (T2999)" {
    const GetHandleInformation = struct {
        extern "kernel32" fn GetHandleInformation(h: w32.HANDLE, flags: *u32) callconv(.winapi) w32.BOOL;
    }.GetHandleInformation;

    var frame_event: ?w32.HANDLE = null;
    var swap_release: ?w32.HANDLE = null;
    const Attempt = struct {
        // The shape of `initOnce`: both events, then a step that fails.
        fn run(fe: *?w32.HANDLE, sr: *?w32.HANDLE, made: *[2]w32.HANDLE) !void {
            fe.* = w32.CreateEventW(null, 1, 0, null);
            sr.* = w32.CreateEventW(null, 1, 1, null);
            errdefer closeSyncEvents(fe, sr);
            made.* = .{ fe.*.?, sr.*.? };
            return error.Injected;
        }
    };
    var made: [2]w32.HANDLE = undefined;
    try std.testing.expectError(error.Injected, Attempt.run(&frame_event, &swap_release, &made));
    try std.testing.expect(frame_event == null);
    try std.testing.expect(swap_release == null);
    var flags: u32 = 0;
    // Positive control: a live event answers.
    const live = w32.CreateEventW(null, 1, 0, null).?;
    try std.testing.expect(GetHandleInformation(live, &flags) != 0);
    _ = w32.CloseHandle(live);
    for (made) |h| try std.testing.expect(GetHandleInformation(h, &flags) == 0);

    // A second close (deinit after a failed init) is a no-op.
    closeSyncEvents(&frame_event, &swap_release);
}

/// One attempt at creating the Win32 window and WGL context, then the core
/// terminal surface (fonts, renderer, PTY, IO). See `init` for why this is a
/// separate function.
fn initOnce(
    self: *Surface,
    app: *App,
    parent: *Window,
    context: apprt.surface.NewSurfaceContext,
) !void {
    if (gl_robust.recovering()) return error.GraphicsDeviceRecovering;
    self.* = .{
        .app = app,
        .parent_window = parent,
    };

    // T113: this pane's identity exists before anything else can ask for it
    // (the IPC registry resolves it, the manifest records it, and the env bake
    // below hands it to the shell). A restore override replaces it further
    // down, before the bake.
    _ = pane_id_mod.generate(&self.pane_id);

    // Create a manual-reset event for synchronizing resize with the
    // renderer thread. Manual-reset so we control exactly when it's reset.
    self.frame_event = w32.CreateEventW(null, 1, 0, null);
    // T2666: manual-reset, signaled = "not holding". Created signaled so a
    // renderer that somehow reads a hold before the first arm never waits.
    self.swap_release = w32.CreateEventW(null, 1, 1, null);
    // T2999: a failed attempt gives both back. `init`'s fallback retry
    // re-assigns `self.*` over them, and a caller that frees the Surface
    // never runs `deinit`, so nothing else would.
    errdefer closeSyncEvents(&self.frame_event, &self.swap_release);
    self.present_lag_ms = @min(
        std.process.parseEnvVarInt("GHOZTTY_PRESENT_LAG_MS", u8, 10) catch 0,
        drag_perf.present_lag_max_ms,
    );

    // Create a WS_CHILD window inside the parent Window container.
    // A parked workspace (T3191) creates its panes under the park host.
    const parent_hwnd = parent.hwnd orelse parent.app.parkHost() orelse return error.Win32Error;
    const sr = parent.surfaceRect();
    // WS_CLIPSIBLINGS is the other half of the container's WS_CLIPCHILDREN
    // (T1031): a layout pass moves several panes, and without it a pane that
    // has already been moved can be painted over by a sibling that is still
    // at its old geometry for the rest of the pass. With the pair in place a
    // relayout is one frame instead of a flash per child.
    //
    // A pane that will be a plain child takes a window a closed pane parked in
    // this top-level when there is one (T2597, `pane_pool.zig`), so its
    // presents land on an allocation the top-level already holds.
    const config_translucent = app.config.@"background-opacity" < 1.0;
    // T2610: the window's presenter exists before this pane's context does,
    // because from step 3c that context joins the presenter's share group.
    // On that path pane windows stop presenting, so neither a layer of their
    // own (T2499) nor a parked window (T2597) buys anything.
    const presenter_on = parent.ensurePresenter();
    // T2515: nor on the composition path, where the pane presents into a swap
    // chain and never into its window. A layer there is worse than useless:
    // the visual composes over it, and once the window turns translucent the
    // dropped layer still sits under the pane at ~40% alpha (WGC grab: 224
    // where the WGL pane reads 204), so the desktop shows through too little.
    const want_layer = !presenter_on and !gl_comp_present.enabled() and
        pane_layer.wantOwnLayer(pane_layer.enabled(), parent.translucent or config_translucent);
    const reused: ?w32.HWND = if (presenter_on or want_layer or !pane_pool.enabled()) null else takeParkedWindow(parent, sr);
    const hwnd = reused orelse w32.CreateWindowExW(
        0,
        App.TERMINAL_CLASS_NAME,
        std.unicode.utf8ToUtf16LeStringLiteral(""),
        w32.WS_CHILD | w32.WS_CLIPSIBLINGS,
        sr.left,
        sr.top,
        @intCast(@max(sr.right - sr.left, 1)),
        @intCast(@max(sr.bottom - sr.top, 1)),
        parent_hwnd,
        null,
        app.hinstance,
        null,
    ) orelse return error.Win32Error;
    if (reused != null) log.info("terminal pane reuses a parked window (GHOZTTY_PANE_REUSE)", .{});
    self.hwnd = hwnd;
    errdefer {
        _ = w32.DestroyWindow(hwnd);
        self.hwnd = null;
    }
    // A parked pane uses the actual shared window's host, which travels with
    // that window; enabled composition alone does not mean a host is ready.
    const tree_owner = parent.sharedWindowWhileParked() orelse parent;
    self.comp_tree_slot.host_ready.store(tree_owner.chrome_host != null, .release);
    // T2566: on the composition path the window spans its banner band. The
    // knob, not the present path: that is decided on the first frame, after
    // the layout has already placed this window.
    self.spans_banner_band = gl_comp_present.enabled();
    // T2515: the window's mode at birth, before the first frame decides the
    // swap chain's alpha. A window that turns translucent later tells it.
    self.window_translucent.store(parent.translucent, .release);
    // A surface of its own, so the GPU memory its presents use goes when the
    // pane does rather than when the window does (T2499, `pane_layer.zig`).
    // Never in a translucent window, or the configured one may turn so: the
    // layer is composed opaque. `dropOwnLayer` undoes it if the window turns
    // translucent later.
    if (want_layer) {
        Window.composeOpaqueLayer(hwnd, "terminal pane");
        self.own_layer = true;
        log.info("terminal pane has its own layer (GHOZTTY_PANE_LAYER)", .{});
    }

    // Accept dropped files so a file dragged onto the terminal pastes
    // its path. WM_DROPFILES is delivered to surfaceWndProc.
    w32.DragAcceptFiles(hwnd, 1);

    // Store the Surface pointer in the window's GWLP_USERDATA so that
    // the WndProc can retrieve it.
    _ = w32.SetWindowLongPtrW(hwnd, w32.GWLP_USERDATA, @bitCast(@intFromPtr(self)));

    // T2615: on the window presenter path the context lives on a hidden
    // helper in the presenter's share group, and the pane window gets no
    // pixel format at all. Any failure there leaves this pane on its own
    // present, as before.
    const shared: ?gl_robust.Created = if (presenter_on) self.initPresenterContext(app, parent) else null;
    errdefer self.dropPresenterContext();

    // T2788: on the composition path the pane renders offscreen and presents
    // through a swap chain, so its window never needs to be a GL drawable.
    // Its context goes on a hidden helper instead: a window that carries a
    // GL pixel format makes every move of it (the fold glide's per-tick
    // `EndDeferWindowPos`) wait on whatever that pane still has on the GPU
    // (release, 120 Hz glide A/B x3: slow batches 45-47% -> 4%, late
    // 325-357 -> 28-37). A pane that falls back to SwapBuffers moves its
    // context back onto its own window (`adoptPaneDrawable`).
    //
    // T3739: never for a reused window that already carries a pixel format.
    // Its context goes on the window itself, made with that format, so a
    // SwapBuffers fallback has nothing to move (`pane_pool.contextHome`).
    const home = pane_pool.contextHome(if (reused) |h| windowPixelFormat(h) else 0);
    if (reused != null) log.info("parked window carries a pixel format: {} (context on the window itself: {})", .{ !home.set_format, !home.helper_ok });
    const on_helper = shared == null and gl_comp_present.enabled() and paneHelperEnabled() and
        home.helper_ok and self.initHelperDrawable(app);

    // Get the device context. With CS_OWNDC, this DC is valid for
    // the lifetime of the window.
    if (shared == null and !on_helper) {
        self.hdc = w32.GetDC(hwnd);
        if (self.hdc == null) return error.Win32Error;
    }
    errdefer if (self.gl_helper == null) {
        _ = w32.ReleaseDC(hwnd, self.hdc.?);
        self.hdc = null;
    };

    // Set up the pixel format for OpenGL. A parked window whose pane drew into
    // it already has it: a window takes one pixel format for life (T2597). One
    // whose pane stayed on a composition helper has none yet (T3739).
    if (shared == null and home.set_format and !on_helper) try self.setupPixelFormat();

    // Create the WGL context — a robust one where the driver offers it, so a
    // graphics driver reset or swap is something the renderer can detect and
    // rebuild from instead of something that takes the process down (T1690).
    const created = shared orelse gl_robust.createContext(@ptrCast(self.hdc.?)) orelse
        return if (gl_robust.recovering()) error.GraphicsDeviceRecovering else error.Win32Error;
    self.hglrc = @ptrCast(created.hglrc);
    if (self.hglrc == null) return error.Win32Error;
    log.info("GL context created robust={}", .{created.robust});
    errdefer {
        _ = gl_loader.active().makeCurrent(null, null);
        _ = gl_loader.active().deleteContext(@ptrCast(self.hglrc.?));
        self.hglrc = null;
    }

    // Query the initial DPI and size. A pane born in a parked workspace sits
    // under the park host on the primary monitor, so it takes the scale of the
    // window its workspace will be shown in instead (T3203).
    self.scale = window_broadcast.initialScale(
        parent.hwnd == null,
        parent.scale,
        w32.GetDpiForWindow(hwnd),
        self.scale,
    );
    self.updateClientSize();

    log.debug("Win32 surface created: {}x{} scale={d:.2}", .{
        self.width,
        self.height,
        self.scale,
    });

    // Show the child window before initializing the core surface.
    // core_surface.init() spawns ConPTY + cmd.exe which needs the
    // window to be visible and have valid dimensions. On the old
    // top-level architecture, ShowWindow was called in createWindow()
    // before core_surface.init(). We must preserve that order.
    _ = w32.ShowWindow(hwnd, w32.SW_SHOW);
    _ = w32.UpdateWindow(hwnd);

    // --- Core terminal surface initialization ---
    const alloc = app.core_app.alloc;

    // Create the themed scrollbar popup (owned by the surface HWND).
    self.scrollbar = try Scrollbar.create(alloc, hwnd, self, &self.comp_overlay_slot);
    errdefer if (self.scrollbar) |sb| {
        sb.destroy();
        self.scrollbar = null;
    };

    // Seed initial theme colors from the app config.
    if (self.scrollbar) |sb| {
        sb.setTheme(
            app.config.background.toTerminalRGB(),
            app.config.foreground.toTerminalRGB(),
        );
    }

    // Register this surface with the core app.
    try app.core_app.addSurface(self);
    errdefer app.core_app.deleteSurface(self);

    // Create a config copy for this surface.
    var config = try apprt.surface.newConfig(app.core_app, &app.config, context);
    defer config.deinit();

    // T185: `newConfig` inherited the focused pane's OSC-7 pwd, which for a
    // shell that never reports (cmd.exe has no prompt hook) is frozen at
    // that pane's STARTING directory. When the focused pane's shell tracks
    // its cwd only in the OS (`pwd_reported` false), override with the
    // shell process's real cwd so ctrl+n / new tab / split land where the
    // user actually is. This runs BEFORE the IPC overrides below, so an
    // explicit `--working-directory` still wins. The same config value is
    // what T144 forwards to the local agent's OPEN, so the override covers
    // exec and agent panes alike.
    // T3772: the Linux folder a WSL pane opened from a WSL pane starts in -
    // the parent's OSC 7 report. The T185 read below only ever produces a
    // Windows process cwd, which a WSL shell cannot use (its folder rides
    // `wsl --cd`), so a plain split or new tab of a WSL pane on a WSL default
    // shell used to land in `~`. Read here, while the focused pane is still
    // the one the user opened us from; applied once the pane's shell is known.
    const inherited_wsl_folder: ?[]const u8 = wsl: {
        if (!apprt.surface.shouldInheritWorkingDirectory(context, &app.config)) break :wsl null;
        // A split asks its own parent (`Window.split_parent`); a tab or
        // window opens from the focused pane, as the T185 read does.
        const rt: *Surface = parent.split_parent orelse
            (app.core_app.focusedSurface() orelse break :wsl null).rt_surface;
        if (rt.shell_family != .wsl) break :wsl null;
        const carena = config._arena.?.allocator();
        break :wsl rt.inheritFolder(carena, .wsl, rt.reportedPwd(carena) orelse rt.pwd);
    };

    if (apprt.surface.shouldInheritWorkingDirectory(context, &app.config)) live: {
        const prev = app.core_app.focusedSurface() orelse break :live;
        // T3754: a folder crosses only within its shell family. A WSL pane's
        // OSC 7 report (`\home\me`) and the Windows folder `wsl.exe` started
        // in are both meaningless to a Windows shell, so a new pane opened
        // from one falls back to its own starting folder - the configured
        // `working-directory`, which `newConfig` overwrote.
        if (prev.rt_surface.shell_family != .windows or defaultFamily(app) != .windows) {
            config.@"working-directory" = app.config.@"working-directory";
            break :live;
        }
        const carena = config._arena.?.allocator();
        const live = prev.rt_surface.livePwd(carena) orelse break :live;
        config.@"working-directory" = .{ .path = live };
    }

    // Capture the focused surface's live (possibly ctrl+scroll-zoomed)
    // font size for `window-inherit-font-size` (Mac parity: embedded.zig
    // newSurfaceOptions). Captured before core_surface.init: focus only
    // moves to this new pane later via the deferred SetFocus, so the
    // focused surface is still the pane the user opened us from. Applied
    // AFTER init via setFontSize so `original_font_size` keeps the config
    // default and reset_font_size returns to it.
    const inherit_font_points: f32 = points: {
        if (!app.config.@"window-inherit-font-size") break :points 0;
        const focused = app.core_app.focusedSurface() orelse break :points 0;
        break :points focused.font_size.points;
    };

    // T3770: whether the overrides below hand this pane a folder of its own,
    // so the per-shell starting folder knows to stand down. Read before they
    // are consumed. `windows_folder_given` is a process cwd (explicit, or the
    // CLI caller's, or inherited) - which a WSL pane ignores, since its folder
    // rides `--cd`; `folder_explicit` is an asked-for one of either kind.
    var folder_explicit = false;
    var windows_folder_given = false;
    var attaching = false;
    if (parent.pending_surface_overrides) |ov| {
        folder_explicit = ov.folder_explicit;
        windows_folder_given = ov.working_directory != null or
            (if (ov.remote) |r| r.working_directory != null else false);
        attaching = if (ov.remote) |r| r.session_id != null else false;
    }
    // Untouched = still the configured `working-directory` (nothing inherited
    // above, or the T3754 cross-family reset put it back).
    const wd_untouched = sameWorkingDirectory(config.@"working-directory", app.config.@"working-directory");

    // Apply IPC overrides (command/cwd/env) queued on the parent window by
    // the IPC server. One-shot: cleared here so a later plain tab/split
    // doesn't inherit them.
    if (parent.pending_surface_overrides) |ov| {
        parent.pending_surface_overrides = null;
        const carena = config._arena.?.allocator();
        // T113: adopt the restored identity BEFORE the env bake below, so the
        // re-attached shell's baked `$GHOZTTY_PANE_ID` still names this pane.
        // A malformed value is dropped (the generated one stands) rather than
        // producing a pane that answers to garbage.
        if (ov.pane_id) |pid| {
            if (pane_id_mod.isValid(pid)) {
                @memcpy(&self.pane_id, pid);
            } else {
                log.warn("session-restore: ignoring malformed pane id '{s}'", .{pid});
            }
        }
        if (ov.shell_spec) |spec| self.setShellSpec(spec);
        if (ov.command_argv) |argv| {
            const copy = try carena.alloc([:0]const u8, argv.len);
            for (argv, 0..) |arg, i| copy[i] = try carena.dupeZ(u8, arg);
            config.command = .{ .direct = copy };
        }
        if (ov.working_directory) |wd| {
            config.@"working-directory" = .{ .path = try carena.dupe(u8, wd) };
        }
        for (ov.env) |env_var| {
            const kv = try std.fmt.allocPrint(
                carena,
                "{s}={s}",
                .{ env_var.key, env_var.value },
            );
            config.env.parseCLI(carena, kv) catch |err| {
                log.warn("IPC env override rejected key={s} err={}", .{ env_var.key, err });
            };
        }
        if (ov.remote) |r| {
            // Recorded BEFORE core_surface.init so remoteBackend() branches
            // the termio backend to `.remote` (remote-machines design §3.2).
            self.remote_conn = r.connection;
            self.remote_is_local_agent = r.local_agent;
            self.remote_working_directory = r.working_directory;
            self.remote_shell = r.shell;
            // Non-null ⇒ ATTACH to a restored session (T89f2) rather than OPEN.
            self.remote_session_id = r.session_id;
            // T109: the persisted screen + the offset it reflects, so the ATTACH
            // asks for a delta instead of the whole ring.
            self.remote_restore_snapshot = r.restore_snapshot;
            self.remote_restore_offset = r.restore_offset;
            // T422: this pane's own banner is coming back, so the
            // session-interrupted notice must not overwrite it.
            self.remote_pane_banner_restored = r.pane_banner_restored;
            // T1687: a fresh shell standing in for a session another pane
            // holds says so.
            self.remote_session_restored_elsewhere = r.session_restored_elsewhere;
            // An explicit remote command travels through the same surface
            // config seam Exec uses; the core only forwards it into the
            // agent OPEN when `wait-after-command` marks it as explicitly
            // requested (the stall-fix invariant — a local default command
            // like the login shell must never reach a remote agent). It is
            // NOT wrapped by the local shell table: the agent applies its
            // own shell's native convention.
            if (r.command) |cmd| {
                config.command = .{ .shell = try carena.dupeZ(u8, cmd) };
                config.@"wait-after-command" = true;
                self.sticky.wait_after_command = true;
                // T468: …with ONE exception to "not wrapped by the local shell
                // table". For the LOCAL agent the flavor table IS the right
                // one (the agent is this machine), and on Windows the
                // keep-alive lives in argv, which cannot ride the command
                // string. The command above still travels as the label.
                self.remote_command_argv = r.command_argv;
            } else if (r.command_argv) |argv| {
                // T3735: a WSL shell with no command (`--shell=wsl:<distro>`)
                // is an argv too - `wsl.exe -d <distro> --cd ~` - and with no
                // command to hang it on it used to be dropped, so the pane
                // opened a bare `wsl.exe` in the `/mnt/c` mirror. Nothing else
                // builds one for a command-less pane (`localAgentArgv`).
                self.remote_command_argv = argv;
            }
        }
    }
    self.shell_family = launchFamily(self.remote_command_argv, self.remote_shell, config.command);

    // T3770: a pane on a shell with its own `shell-working-directory` starts
    // there when nothing above gave it a folder. A cross-machine pane's
    // folders belong to that machine, and a re-attached session is already
    // somewhere.
    const local = self.remote_conn == null or self.remote_is_local_agent;
    // T3772: a WSL pane opened from a WSL pane keeps that pane's folder, ahead
    // of its shell's own starting folder (T3770: a pane opened from a pane of
    // the same kind follows it). Only for a pane on the default shell: a shell
    // picked by name (`--shell`, the palette, the + menu) was handed its
    // folder by whoever picked it.
    var inherited = false;
    if (local and !attaching and !folder_explicit and self.shell_family == .wsl and self.shellSpec() == null) {
        if (inherited_wsl_folder) |f| {
            inherited = self.applyWslFolder(&config, f) catch |err| err: {
                log.warn("inherited wsl folder not applied err={}", .{err});
                break :err false;
            };
            log.info("inherit cwd: wsl folder={s} applied={}", .{ f, inherited });
        }
    }
    if (local and !attaching and !folder_explicit and !inherited) {
        self.applyShellStartingFolder(&config, wd_untouched and !windows_folder_given) catch |err|
            log.warn("shell-working-directory not applied err={}", .{err});
    }

    // T113: bake `$GHOZTTY_PANE_ID` into the pane's environment, the way the
    // Mac apprt does via `surface_cfg.environmentVariables`. This rides the
    // surface config's `env` overrides on purpose: that is the ONE seam both
    // backends read — an exec pane applies it last as `env_override`, and an
    // agent-backed pane (session-persistence is on by default, so that is
    // every local pane) has it forwarded verbatim in the OPEN's env, which the
    // agent also replays when it RELAUNCHes a tombstone. Applied AFTER the IPC
    // overrides so the ghoztty-owned id always wins over a stray `--env`.
    {
        const carena = config._arena.?.allocator();
        const kv = try std.fmt.allocPrint(
            carena,
            "GHOZTTY_PANE_ID={s}",
            .{self.paneId()},
        );
        config.env.parseCLI(carena, kv) catch |err| {
            log.warn("pane id env bake failed err={}", .{err});
        };
    }

    // T118: bake this app's own IPC endpoint too, through the same seam and
    // for the same reason — so an IPC command run inside the pane drives THIS
    // instance rather than whichever build `ghoztty` on `$PATH` resolves to.
    // On Windows the value is a pipe name, but the var keeps the documented
    // `GHOZTTY_IPC_SOCKET` spelling (see `apprt.ipc.socket_env`). Riding the
    // `env` overrides carries it to all three spawn paths for free: plain
    // exec applies it as `env_override`, the agent forwards it in the OPEN
    // (and replays it on RELAUNCH), and a remote pane gets it too — a remote
    // pane's IPC still belongs to the LOCAL app.
    if (app.ipcEndpoint()) |endpoint| {
        const carena = config._arena.?.allocator();
        const kv = try std.fmt.allocPrint(
            carena,
            "{s}={s}",
            .{ apprt.ipc.socket_env, endpoint },
        );
        config.env.parseCLI(carena, kv) catch |err| {
            log.warn("ipc endpoint env bake failed err={}", .{err});
        };
    }

    // T2605: tell an agent in the pane where the Ghoztty skill is.
    // `$GHOZTTY_AGENT_SETUP` names the `+agent-setup` verb, so a session
    // that inspects its environment finds the bundled skill instead of the
    // archived plugin repo on the web. Same seam as the two above, so it
    // reaches exec, agent-backed and relaunched panes alike.
    {
        const carena = config._arena.?.allocator();
        const kv = try std.fmt.allocPrint(
            carena,
            "{s}={s}",
            .{ agent_setup.pane_env, agent_setup.pane_env_value },
        );
        config.env.parseCLI(carena, kv) catch |err| {
            log.warn("agent setup env bake failed err={}", .{err});
        };
    }

    // T492: bake `$GHOZTTY_WINDOW_NAME` from the window's canonical IPC name,
    // so panes of an AUTO-named window (Ctrl+N, bare `+new-window`, restore)
    // can target their own window. The Mac injects windowName into the surface
    // config the same way; here `Window.init` has always claimed `ipc_name`
    // before its first surface exists, so every non-quick-terminal pane —
    // first tab, later tabs, splits — reads the name the window actually
    // HOLDS (an adopted `--target` that lost its name to an incumbent bakes
    // the minted fallback, which is the routable one). Only when nothing set
    // it yet: an explicit `--target`/`--env` override or a user `env` config
    // arrived via the overrides above and wins. Quick terminals have no IPC
    // name and keep the core's per-surface fallback.
    if (parent.ipc_name) |wn| {
        if (config.env.map.get("GHOZTTY_WINDOW_NAME") == null) {
            const carena = config._arena.?.allocator();
            const kv = try std.fmt.allocPrint(
                carena,
                "GHOZTTY_WINDOW_NAME={s}",
                .{wn},
            );
            config.env.parseCLI(carena, kv) catch |err| {
                log.warn("window name env bake failed err={}", .{err});
            };
        }
    }

    // Initialize the core surface. This sets up fonts, the renderer, PTY,
    // and spawns the renderer + IO threads.
    try self.core_surface.init(
        alloc,
        &config,
        app.core_app,
        app,
        self,
    );

    // Apply the inherited font size (embedded.zig applies opts.font_size
    // the same way, post-init). Non-fatal: a font failure must not kill
    // surface creation.
    if (inherit_font_points != 0 and
        inherit_font_points != self.core_surface.font_size.points)
    {
        var font_size = self.core_surface.font_size;
        font_size.points = inherit_font_points;
        self.core_surface.setFontSize(font_size) catch |err| {
            log.warn("failed to inherit font size err={}", .{err});
        };
    }

    // The remote cwd/shell strings were borrowed from the IPC request arena
    // for the duration of core_surface.init only (termio.Remote duped them).
    // Clear them so nothing dangles past the request. `remote_conn` stays:
    // it is owned by the parent Window and outlives this surface.
    self.remote_working_directory = null;
    self.remote_shell = null;
    self.remote_command_argv = null;
    // T109: the backend has copied the screen. Don't retain a pointer into
    // the restore override that expires when the pane has been built.
    self.remote_restore_snapshot = null;
    self.remote_restore_offset = 0;

    // Mark the surface as ready. Before this point, Win32 messages
    // (triggered by ShowWindow, wglCreateContext, etc.) must be ignored.
    self.core_surface_ready = true;

    // T2604: an agent installed while the app runs is usually first run from
    // a NEW pane (its installer edits PATH, which only a new shell sees), so
    // a new pane is when to look for one that has never been offered setup.
    // Spaced and off-thread; a no-op when every agent has an answer.
    @import("AgentIntegration.zig").recheckSoon(app);
    self.core_surface_initialized = true;

    // The core and its renderer start out FOCUSED, and focus is otherwise
    // reported only on WM_SETFOCUS/WM_KILLFOCUS - so a pane that never held
    // focus (a restored session, a split made in a background window) was
    // drawn as the focused one forever, at the focused pane's frame rate
    // (T1951). Say so when it is not the focused window - POSTED, because
    // this runs inside window creation, and a direct focus call from here is
    // a cycle in the error sets the compiler cannot resolve. The tag lets the
    // handler drop it if the pane gained focus while it was queued.
    if (self.hwnd) |h| if (w32.GetFocus() != h) {
        _ = w32.PostMessageW(h, w32.WM_KILLFOCUS, 0, initial_unfocus_tag);
    };

    // Seed the cached pwd HERE, not on the first `+list` (T111b). The value
    // is already final: `Termio.init` → `backend.initTerminal` sets the
    // initial pwd synchronously before this point, and every later change
    // arrives as a `.pwd` action. Seeding now costs one uncontended lock on
    // a pane that has not produced a byte yet; seeding lazily charged that
    // same lock to whichever `+list` happened to see the pane first, which
    // under a flood is not cheap at all — measured at a 19.2 s `+list`
    // handler when the first sighting landed on a storm pane.
    if (self.core_surface.pwd(self.app.core_app.alloc)) |maybe| {
        if (maybe) |p| {
            defer self.app.core_app.alloc.free(p);
            self.setPwd(p);
        } else self.setPwd("");
    } else |_| {}

    // Report the OS color scheme so OSC 10/11 queries and `light:`/`dark:`
    // conditional config start out correct (T26). WM_SETTINGCHANGE keeps
    // it current afterwards.
    self.core_surface.colorSchemeCallback(Window.systemColorScheme()) catch |err| {
        log.warn("initial color scheme report failed err={}", .{err});
    };
}

pub fn deinit(self: *Surface) void {
    log.debug("surface deinit: start addr={x}", .{@intFromPtr(self)});

    // Drop IPC names pointing at this pane before the memory can be
    // recycled. Registry targets are keyed on the PaneView leaf (T90c), so
    // a surface that never made it into a tree — an init that failed before
    // `PaneView.createTerminal` — has no names to drop.
    if (self.pane_view) |pv| self.app.ipcForget(.{ .pane = pv });

    if (self.fill_sheet_buf.len != 0) {
        std.heap.page_allocator.free(self.fill_sheet_buf);
        self.fill_sheet_buf = &.{};
    }

    if (self.title) |t| {
        self.app.core_app.alloc.free(t);
        self.title = null;
    }

    if (self.title_from_terminal) |t| {
        self.app.core_app.alloc.free(t);
        self.title_from_terminal = null;
    }

    if (self.pwd) |p| {
        self.app.core_app.alloc.free(p);
        self.pwd = null;
    }

    if (self.core_surface_initialized) {
        log.debug("surface deinit: core_surface.deinit start", .{});
        self.core_surface.deinit();
        log.debug("surface deinit: core_surface.deinit done", .{});

        self.app.core_app.deleteSurface(self);
        log.debug("surface deinit: deleteSurface done", .{});
    }
    // The renderer thread is joined and has retracted its handle; the
    // window's tree lets go of the visual here (T2553).
    self.dropTreeVisual();
    self.tree_shadow_kept.release();
    // And of the drag's clip on the pane's own visual (T2933).
    self.drag_card_clip.deinit();

    // Snapshot buffer: freed only after core_surface.deinit so the
    // renderer thread (the only other toucher) is already joined.
    if (self.snap_buffer.len > 0) {
        self.app.core_app.alloc.free(self.snap_buffer);
        self.snap_buffer = &.{};
    }
    if (self.snap_dib) |dib| {
        _ = w32.DeleteObject(dib);
        self.snap_dib = null;
        self.snap_dib_bits = null;
    }

    closeSyncEvents(&self.frame_event, &self.swap_release);
    log.debug("surface deinit: frame_event closed", .{});

    if (self.hglrc) |hglrc| {
        log.debug("surface deinit: wglMakeCurrent(null)", .{});
        _ = gl_loader.active().makeCurrent(null, null);
        log.debug("surface deinit: wglDeleteContext", .{});
        _ = gl_loader.active().deleteContext(@ptrCast(hglrc));
        self.hglrc = null;
    }
    log.debug("surface deinit: GL context cleaned up", .{});

    // T2615: the renderer has stopped, so the link and the helper go. The
    // helper owns `hdc` on that path.
    if (self.present_link != null or self.gl_helper != null) self.dropPresenterContext();

    if (self.hdc) |hdc| {
        if (self.hwnd) |hwnd| {
            log.debug("surface deinit: ReleaseDC", .{});
            _ = w32.ReleaseDC(hwnd, hdc);
        }
        self.hdc = null;
    }
    log.debug("surface deinit: DC released", .{});

    // Destroy the themed scrollbar before the surface HWND is gone.
    if (self.scrollbar) |sb| {
        sb.destroy();
        self.scrollbar = null;
    }

    // Destroy the dim overlay before the surface HWND (its owner) is gone.
    if (self.dim_overlay) |d| {
        d.destroy();
        self.dim_overlay = null;
    }
    // ...and the bell frame, for the same reason (T1919).
    if (self.bell_border) |b| {
        b.destroy();
        self.bell_border = null;
    }

    // Close an open banner editor targeting this pane (T35) — e.g. an IPC
    // `+close` while the dialog is up; its surface pointer must not dangle.
    if (self.parent_window.banner_dialog) |dlg| {
        if (dlg.surface == self) dlg.cancel();
    }

    // Destroy the banner overlay before the surface HWND (its owner) is
    // gone, and free the banner source (T35).
    if (self.banner_overlay) |b| {
        b.destroy();
        self.banner_overlay = null;
    }
    if (self.banner_text) |t| {
        self.app.core_app.alloc.free(t);
        self.banner_text = null;
    }

    // T412: the cached screen snapshot dies with the pane it describes.
    if (self.last_snapshot) |s| {
        self.app.core_app.alloc.free(s);
        self.last_snapshot = null;
    }

    // Same for the read-only badge (T445).
    if (self.readonly_badge) |b| {
        b.destroy();
        self.readonly_badge = null;
    }

    // ...and the key-state pill (T446), which also owns an animation timer
    // that must be killed before its window goes away.
    if (self.key_state_indicator) |k| {
        k.destroy();
        self.key_state_indicator = null;
    }

    // Destroy popup windows and their GDI resources.
    if (self.search_hwnd) |popup| {
        _ = w32.DestroyWindow(popup);
        self.search_hwnd = null;
        self.search_edit = null;
        self.search_count_label = null;
    }
    if (self.search_font) |f| {
        _ = w32.DeleteObject(f);
        self.search_font = null;
    }
    if (self.link_preview_hwnd) |h| {
        _ = w32.DestroyWindow(h);
        self.link_preview_hwnd = null;
    }
    if (self.link_font) |f| {
        _ = w32.DeleteObject(f);
        self.link_font = null;
    }
    if (self.palette_hwnd) |popup| {
        _ = w32.DestroyWindow(popup);
        self.palette_hwnd = null;
        self.palette_edit = null;
    }
    if (self.palette_font) |f| {
        _ = w32.DeleteObject(f);
        self.palette_font = null;
    }
    self.freePalettePaintFonts();
    self.freePaletteJumpEntries();
    self.freePaletteShellStep();

    // Reap the child HWND, but not from this stack (T681). Calling
    // DestroyWindow here is what the first win32 commit found segfaulting
    // inside OPENGL32.dll's window-destruction hook, on the same stack that
    // had just deleted the WGL context — so the handle is POSTED to the app's
    // message-only window and destroyed from the top of the message loop
    // instead, with the renderer thread joined, the context deleted and the DC
    // released. Leaving it for the parent window's own teardown (what this did
    // until T681) leaked one USER object per closed pane for the life of the
    // app, and USER objects are a per-process quota of 10k.
    //
    // Clearing GWLP_USERDATA first does double duty: it stops surfaceWndProc
    // from touching this soon-to-be-freed Surface, and it is the second factor
    // `App.performSurfaceReap` checks so a handle Win32 recycled in the
    // meantime is never destroyed out from under its new owner.
    //
    // A plain child's window is parked for the next pane in the same
    // top-level instead (T2597, `pane_pool.zig`): hidden, unowned, and
    // destroyed with the top-level if nothing takes it.
    if (self.hwnd) |hwnd| {
        _ = w32.SetWindowLongPtrW(hwnd, w32.GWLP_USERDATA, 0);
        if (!self.parkWindow(hwnd)) self.app.reapSurfaceHwnd(hwnd);
    }
    self.hwnd = null;
    log.debug("surface deinit: complete", .{});
}

/// Park this closing pane's window in its top-level's pool (T2597). False
/// when it may not be parked, and the caller reaps it as before.
fn parkWindow(self: *Surface, hwnd: w32.HWND) bool {
    const win = self.parent_window;
    // T2615: a window presenter pane's window has no pixel format, and the
    // pool's reason to exist (presents onto an allocation the top-level
    // already holds) is gone on that path.
    if (win.presenter != null) return false;
    const win_hwnd = win.hwnd orelse return false;
    if (!pane_pool.mayPark(.{
        .enabled = pane_pool.enabled(),
        .own_layer = self.own_layer,
        .window_closing = win.closing,
        .parent_matches = w32.GetParent(hwnd) == win_hwnd,
        // T3000: a composition pane that never left its helper gave its
        // window no pixel format; the window holds no allocation to reuse.
        .carries_format = windowPixelFormat(hwnd) != 0,
    })) {
        log.debug("terminal pane window not parked (destroyed)", .{});
        return false;
    }
    _ = w32.ShowWindow(hwnd, w32.SW_HIDE);
    if (!win.pane_pool.give(hwnd)) return false;
    log.info("terminal pane window parked for reuse (GHOZTTY_PANE_REUSE)", .{});
    return true;
}

/// Take a window a closed pane parked in `win` (T2597), placed at `sr` and
/// still hidden, or null when there is none still ours.
fn takeParkedWindow(win: *Window, sr: w32.RECT) ?w32.HWND {
    const win_hwnd = win.hwnd orelse return null;
    while (win.pane_pool.take()) |h| {
        var cls: [40]u16 = undefined;
        const n = w32.GetClassNameW(h, &cls, cls.len);
        if (!pane_pool.reusable(.{
            .class_matches = n > 0 and std.mem.eql(u16, cls[0..@intCast(n)], App.TERMINAL_CLASS_NAME),
            .userdata = @bitCast(w32.GetWindowLongPtrW(h, w32.GWLP_USERDATA)),
            .parent_matches = w32.GetParent(h) == win_hwnd,
        })) continue;
        _ = w32.SetWindowPos(
            h,
            null,
            sr.left,
            sr.top,
            @max(sr.right - sr.left, 1),
            @max(sr.bottom - sr.top, 1),
            w32.SWP_NOZORDER | w32.SWP_NOACTIVATE,
        );
        return h;
    }
    return null;
}

/// The window presenter path's context (T2615): a hidden helper with the pane
/// pixel format, a context on it in the presenter's share group, and the
/// link the renderer publishes through. Sets `hdc`, `gl_helper` and
/// `present_link`; null, with all three left unset, when any step fails.
fn initPresenterContext(self: *Surface, app: *App, parent: *Window) ?gl_robust.Created {
    const presenter = parent.presenter orelse return null;
    const helper = WindowPresenter.createHelper(app.hinstance) orelse {
        log.warn("window presenter: helper window failed; this pane presents itself", .{});
        return null;
    };
    const hdc = w32.GetDC(helper) orelse {
        _ = w32.DestroyWindow(helper);
        return null;
    };
    setupGlPixelFormat(hdc) catch {
        _ = w32.ReleaseDC(helper, hdc);
        _ = w32.DestroyWindow(helper);
        log.warn("window presenter: helper pixel format failed; this pane presents itself", .{});
        return null;
    };
    const shared = presenter.createSharedContext(hdc) orelse {
        _ = w32.ReleaseDC(helper, hdc);
        _ = w32.DestroyWindow(helper);
        log.warn("window presenter: shared context failed; this pane presents itself", .{});
        return null;
    };
    const created = shared.created;
    const link = presenter.link(self.hwnd.?, self, shared.gen) orelse {
        _ = gl_loader.active().deleteContext(created.hglrc);
        _ = w32.ReleaseDC(helper, hdc);
        _ = w32.DestroyWindow(helper);
        return null;
    };
    self.hdc = hdc;
    self.gl_helper = helper;
    self.present_link = link;
    log.info("terminal pane hands its frames to the window presenter robust={}", .{created.robust});
    return created;
}

/// `GHOZTTY_PANE_GL_HELPER=0` keeps a composition-path pane's context on its
/// own window (the pre-T2788 shape). On by default.
pub const pane_helper_knob = "GHOZTTY_PANE_GL_HELPER";

fn paneHelperEnabled() bool {
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, pane_helper_knob) catch return true;
    defer std.heap.page_allocator.free(raw);
    return !gl_comp_present.knobOff(raw);
}

/// T2788: `hdc` on a hidden helper with the pane pixel format, so the pane
/// window itself never takes one. False, with nothing left behind, on any
/// failure: the pane then makes its context on its own window as before.
fn initHelperDrawable(self: *Surface, app: *App) bool {
    const helper = WindowPresenter.createHelper(app.hinstance) orelse return false;
    const hdc = w32.GetDC(helper) orelse {
        _ = w32.DestroyWindow(helper);
        return false;
    };
    setupGlPixelFormat(hdc) catch {
        _ = w32.ReleaseDC(helper, hdc);
        _ = w32.DestroyWindow(helper);
        return false;
    };
    self.hdc = hdc;
    self.gl_helper = helper;
    log.info("terminal pane context on a hidden helper (composition path; GHOZTTY_PANE_GL_HELPER=0 opts out)", .{});
    return true;
}

/// T2788: this composition-path pane is dropping to SwapBuffers, which needs
/// its context current on its OWN window: give that window the pane pixel
/// format and move the context onto its DC. Renderer thread, with the
/// context current. True when the pane's window is now the drawable, or
/// already was (no helper, or the presenter path, whose helper is its
/// drawable by design).
pub fn adoptPaneDrawable(self: *Surface) bool {
    if (self.gl_helper == null or self.present_link != null or self.helper_hdc != null) return true;
    const hwnd = self.hwnd orelse return false;
    const hglrc = self.hglrc orelse return false;
    const dc = w32.GetDC(hwnd) orelse return false;
    const carried = GetPixelFormat(dc);
    if (carried == 0) setupGlPixelFormat(dc) catch {
        log.warn("pane window pixel format failed (GetLastError={}); the context stays on its helper", .{w32.GetLastError()});
        _ = w32.ReleaseDC(hwnd, dc);
        return false;
    };
    const simulated = simulateAdoptFail();
    if (simulated or gl_loader.active().makeCurrent(@ptrCast(dc), @ptrCast(hglrc)) == 0) {
        // T3739: name both formats, so a mismatch reads as one in the log.
        const err = w32.GetLastError();
        const helper_format = if (self.hdc) |h| GetPixelFormat(h) else 0;
        log.warn(
            "pane context could not move onto its window: GetLastError={} window format={} (carried={}) helper format={} simulated={}",
            .{ err, GetPixelFormat(dc), carried != 0, helper_format, simulated },
        );
        // The context was current on the helper; put it back there, so the
        // renderer still has a current context to retry the composition path
        // with (`OpenGL.compLeaveHelper`).
        if (self.hdc) |h| _ = gl_loader.active().makeCurrent(@ptrCast(h), @ptrCast(hglrc));
        _ = w32.ReleaseDC(hwnd, dc);
        return false;
    }
    self.helper_hdc = self.hdc;
    self.hdc = dc;
    // T2830: the pane's window by handle, so an on-screen run can tie the
    // move to the pane it films (comp-present-onscreen.ps1's fallback arm).
    log.info("terminal pane context moved onto its own window for SwapBuffers hwnd={d}", .{@intFromPtr(hwnd)});
    return true;
}

extern "gdi32" fn GetPixelFormat(hdc: w32.HDC) callconv(.winapi) i32;

/// `GHOZTTY_PANE_ADOPT_SIMULATE_FAIL=1` (debug builds only, T3739): every
/// `adoptPaneDrawable` fails as if `wglMakeCurrent` had refused the pane's
/// window, so the stranded-pane retry can be watched (test\win32\comp-present.ps1
/// arm R2). Never read in a release build.
fn simulateAdoptFail() bool {
    if (comptime @import("builtin").mode != .Debug) return false;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_PANE_ADOPT_SIMULATE_FAIL") catch return false;
    defer std.heap.page_allocator.free(raw);
    return gl_comp_present.knobOn(raw);
}

/// The pixel format `hwnd` carries (0: none yet). Terminal pane windows are
/// CS_OWNDC, so the DC asked for here is the one the pane will use.
fn windowPixelFormat(hwnd: w32.HWND) i32 {
    const dc = w32.GetDC(hwnd) orelse return 0;
    defer _ = w32.ReleaseDC(hwnd, dc);
    return GetPixelFormat(dc);
}

/// The window turned translucent or opaque (T2515, `window_translucent`).
/// UI thread; a change forces a frame, so the composition path re-decides
/// the frame's alpha (or its swap chain) now rather than at the next draw.
pub fn setWindowTranslucent(self: *Surface, on: bool) void {
    if (self.window_translucent.swap(on, .acq_rel) != on) self.kickRenderer();
}

/// See `window_translucent`. Renderer thread.
pub fn windowTranslucent(self: *const Surface) bool {
    return self.window_translucent.load(.acquire);
}

/// Wake this pane's renderer for a forced frame. Any thread: the window
/// presenter calls it after rebuilding its context (T2616), so a pane with
/// nothing new to draw still notices that its context is in the old group.
pub fn kickRenderer(self: *Surface) void {
    self.core_surface.renderer_thread.force_frame.store(true, .release);
    self.core_surface.renderer_thread.wakeup.notify() catch {};
}

/// Wake the renderer thread without forcing a frame (T3092): a hidden pane's
/// renderer draws nothing, but runs `OpenGL.hiddenWake` for work its hidden
/// release still owes.
pub fn wakeRenderer(self: *Surface) void {
    self.core_surface.renderer_thread.wakeup.notify() catch {};
}

/// Undo `initPresenterContext`'s window and link (the context is the
/// caller's, like any other). Safe when it never ran.
fn dropPresenterContext(self: *Surface) void {
    if (self.present_link) |l| WindowPresenter.freeLink(self.app.core_app.alloc, l);
    self.present_link = null;
    if (self.gl_helper) |helper| {
        if (self.helper_hdc) |hdc| {
            // T2788: the context moved onto the pane window; `hdc` is that
            // window's now and the caller releases it with the window.
            _ = w32.ReleaseDC(helper, hdc);
            self.helper_hdc = null;
        } else {
            if (self.hdc) |hdc| _ = w32.ReleaseDC(helper, hdc);
            self.hdc = null;
        }
        _ = w32.DestroyWindow(helper);
    }
    self.gl_helper = null;
}

/// Set up a pixel format suitable for OpenGL rendering.
fn setupPixelFormat(self: *Surface) !void {
    try setupGlPixelFormat(self.hdc.?);
}

/// The terminal pane's pixel format on any window's DC. The window presenter
/// (T2610, `WindowPresenter.zig`) takes the same one, so a pane context and
/// the presenter's can share a group.
pub fn setupGlPixelFormat(hdc: w32.HDC) !void {
    // Colour and alpha only: no depth or stencil buffer (T2981,
    // `gl_pixel_format.zig` says why).
    const pfd = gl_pixel_format.descriptor();

    // Through the chosen implementation, not gdi32 directly (T1251): a
    // standalone fallback such as Mesa's `opengl32.dll` owns its own pixel
    // formats, and GDI knows nothing about them.
    const gl = gl_loader.active();
    // Remembered after the first window (T4506): a full pick enters the
    // driver ~600 times, and each entry rolls a driver race.
    const format = gl_pixel_format.chooseCached(gl, hdc, &pfd);
    if (format == 0) return error.Win32Error;

    if (gl.setPixelFormat(@ptrCast(hdc), format, &pfd) == 0)
        return error.Win32Error;
}

/// Update the DPI scale factor from the window's DPI.
fn updateDpiScale(self: *Surface) void {
    if (self.hwnd) |hwnd| {
        const dpi = w32.GetDpiForWindow(hwnd);
        if (dpi != 0) {
            self.scale = @as(f32, @floatFromInt(dpi)) / 96.0;
        }
    }
}

/// Update the cached client area size.
fn updateClientSize(self: *Surface) void {
    if (self.hwnd) |hwnd| {
        var rect: w32.RECT = undefined;
        if (w32.GetClientRect(hwnd, &rect) != 0) {
            self.width = @intCast(rect.right - rect.left);
            self.height = banner_layout.gridHeight(@intCast(rect.bottom - rect.top), self.gridBand());
        }
    }
}

// -----------------------------------------------------------------------
// Methods called by the core Surface.zig (rt_surface.*)
// -----------------------------------------------------------------------

pub fn getContentScale(self: *const Surface) !apprt.ContentScale {
    return .{ .x = self.scale, .y = self.scale };
}

pub fn getSize(self: *const Surface) !apprt.SurfaceSize {
    return .{ .width = self.width, .height = self.height };
}

pub fn getCursorPos(self: *const Surface) !apprt.CursorPos {
    if (self.button_pos) |pos| return pos; // Event coordinates, not a later sample.
    // The core measures from the grid's top, which sits below the banner
    // band a spanning window carries (T2567); both answers move up by it.
    const band = self.gridBand();
    if (self.hwnd) |hwnd| {
        var point: w32.POINT = undefined;
        if (w32.GetCursorPos_(&point) != 0) {
            _ = w32.ScreenToClient(hwnd, &point);
            return .{
                .x = @floatFromInt(point.x),
                .y = @floatFromInt(banner_layout.gridY(point.y, band)),
            };
        }
    }
    // GetCursorPos failed (not the input desktop: locked workstation, secure
    // desktop, disconnected RDP, or a background test desktop). The last
    // position carried by a mouse message is the right answer there — and is
    // in fact the more accurate one, being synchronized with the event.
    if (self.last_cursor_client) |p| return .{
        .x = @floatFromInt(p.x),
        .y = @floatFromInt(banner_layout.gridY(p.y, band)),
    };
    // Nothing to fall back on. Signal failure rather than returning a bogus
    // {0,0} origin, so the core skips the mouse computation instead of
    // resolving it against the top-left cell (which produced spurious
    // hover/selection at 0,0).
    return error.GetCursorPosFailed;
}

pub fn getTitle(self: *const Surface) ?[:0]const u8 {
    return self.title;
}

/// Notify the core whether this surface is currently visible. When a surface
/// is occluded (background tab, hidden split-zoom pane, minimized window) the
/// renderer skips rebuilding/rendering frames until it is visible again
/// (src/renderer/Thread.zig). The core mailbox dedupes redundant states, so
/// re-asserting the same visibility (e.g. on every layout pass) is cheap.
pub fn setVisible(self: *Surface, visible: bool) void {
    // Hide the hovered-URL bubble when this surface is occluded so a stale
    // preview doesn't float over the newly-active tab.
    if (!visible) {
        if (self.link_preview_hwnd) |h| _ = w32.ShowWindow(h, w32.SW_HIDE);
    } else {
        // Shown by any route - a tab switch while the window was hidden
        // included - so a later tab-hide is not taken for a window-hide.
        self.window_hidden.store(false, .release);
    }
    if (!self.core_surface_ready) return;
    // Forward changes only (T1951): the visibility poll re-asserts a hidden
    // window's state four times a second, and every forward wakes the
    // renderer to build a frame it then does not draw.
    if (self.reported_visible == visible) return;
    self.reported_visible = visible;
    self.core_surface.occlusionCallback(visible) catch |err| {
        log.warn("occlusionCallback failed err={}", .{err});
    };
}

/// Tell the renderer how much anybody is looking at this pane's window
/// (T3761, `renderer/pace.zig`). Changes only: the visibility poll re-asserts
/// it four times a second.
pub fn setPace(self: *Surface, pace: pace_cap.Pace) void {
    if (!self.core_surface_ready) return;
    if (self.reported_pace == pace) return;
    self.reported_pace = pace;
    self.core_surface.paceCallback(pace) catch |err| {
        log.warn("paceCallback failed err={}", .{err});
    };
}

/// Show (or reposition) this pane's dim overlay at the given fill color
/// (COLORREF) and alpha. Lazily creates the overlay popup on first use.
/// Called by Window.updateDimOverlays (T74).
pub fn showDimOverlay(self: *Surface, color: u32, alpha: u8, batch: ?*?w32.HDWP) void {
    const hwnd = self.hwnd orelse return;
    if (self.dim_overlay == null) {
        self.dim_overlay = DimOverlay.create(
            self.app.core_app.alloc,
            hwnd,
            self.app.hinstance,
            &self.comp_overlay_slot,
        ) catch |err| {
            log.warn("dim overlay create failed err={}", .{err});
            return;
        };
    }
    // The wash covers the banner band above the terminal too (T2308), the
    // way Mac's dim covers the whole pane.
    self.dim_overlay.?.setBand(self.dimBand());
    // A read-only badge needs the wash to be the popup, to stack over it.
    _ = self.dim_overlay.?.setCoversPopups(self.readonlyBadgeWanted());
    _ = self.dim_overlay.?.show(color, alpha, batch);
    // An elevated pane's wash takes its card's rounded shape (T1831).
    if (self.pane_view) |pv| self.dim_overlay.?.matchOwnerRegion(pv.card_region_key);
}

/// The banner band this pane's wash also covers (T2308), and how it may.
fn dimBand(self: *const Surface) DimOverlay.Band {
    const grid: i32 = @intCast(self.gridBand());
    const b = self.banner_overlay orelse return .{ .grid = grid };
    return .{
        .height = @max(b.inset, 0),
        .corner = b.card_corner,
        // A spanning window already reaches over the band (T2568).
        .in_owner = grid > 0,
        // A card drawn in the pane's tree is covered from the tree (T2618).
        .in_tree = b.on_visual,
        .grid = grid,
    };
}

/// The banner moved between its popup and the pane's tree (T2559): a shown
/// wash follows it onto the path that can cover it there (T2618).
pub fn bannerPathChanged(self: *Surface) void {
    const d = self.dim_overlay orelse return;
    d.setBand(self.dimBand());
    if (d.reshow()) self.seatDimOverChrome();
}

/// Stack this pane's dim over its chrome popups, the way Mac's dim is the
/// last layer of the pane: the banner strip (T2308), then the read-only
/// badge, the bell frame and the sidebar-hover tint (T2335) - and the
/// key-state pill back over the dim, which Mac keeps above it (`.zIndex(1)`).
/// Run after any of them is placed or shown, since that can re-seat it. A
/// wash on the pane's visual has nothing to order and pays one test.
pub fn seatDimOverChrome(self: *Surface) void {
    const d = self.dim_overlay orelse return;
    if (d.shownPopup() == null) return;
    if (self.banner_overlay) |b| _ = d.seatOver(b.hwnd);
    if (@import("DimOverlay.zig").T2335_NEUTERED) return;
    if (self.readonly_badge) |b| _ = d.seatOver(b.hwnd);
    if (self.bell_border) |b| _ = d.seatOver(b.hwnd);
    if (self.pane_view) |pv| {
        if (pv.hover_tint) |t| _ = d.seatOver(t.hwnd);
    }
    if (self.key_state_indicator) |k| _ = d.seatAbove(k.hwnd);
}

/// The pane shows its read-only badge (T445): a terminal mode, read from the
/// core surface the badge is driven from.
fn readonlyBadgeWanted(self: *const Surface) bool {
    return self.core_surface_ready and self.core_surface.readonly;
}

/// Hide this pane's dim overlay if it exists.
pub fn hideDimOverlay(self: *Surface) void {
    if (self.dim_overlay) |d| d.hide();
}

/// Show, reposition, fade or hide this pane's bell frame (T1919): on while
/// `bell-features` has `border` and the pane has rung since it was last
/// looked at (Mac's `BellBorderOverlay(bell: surfaceView.bell)`). Driven from
/// the state, like the read-only badge, so the frame follows the pane through
/// every layout path. A pane that never rang pays one bool test.
pub fn updateBellBorder(self: *Surface) void {
    const want = self.bell and self.app.config.@"bell-features".border;
    if (!want and self.bell_border == null) return;
    const hwnd = self.hwnd orelse return;
    if (self.bell_border == null) {
        self.bell_border = BellBorder.create(
            self.app.core_app.alloc,
            hwnd,
            self.app.hinstance,
            &self.comp_overlay_slot,
        ) catch |err| {
            log.warn("bell border create failed err={}", .{err});
            return;
        };
        self.bell_border.?.grid_band = &self.grid_band;
    }
    const b = self.bell_border.?;
    if (self.pane_view) |pv| b.matchOwnerRegion(pv.card_region_key);
    b.update(want, self.scale);
    // A frame shown on an unfocused pane goes under its dim (T2335).
    self.seatDimOverChrome();
}

/// Show, reposition or hide this pane's read-only badge to match
/// `core_surface.readonly` (T445).
///
/// Driven from the STATE rather than from the `.readonly` action, so a tab
/// switch, a split-divider drag, a DPI change and a session restore all keep
/// the badge honest — an action-only path marks the pane once and then lets
/// the badge drift away from the pane it is glued to. Idempotent and cheap:
/// a pane that is not read-only and never has been pays one bool test.
pub fn updateReadonlyBadge(self: *Surface) void {
    if (!self.core_surface_ready) return;
    // The badge decides which path the wash is on (T2335): a pane turned
    // read-only while unfocused moves its wash to the popup, over the badge,
    // and back to the pane's visual when it leaves the mode.
    defer self.syncDimToBadge();
    if (!self.core_surface.readonly) {
        if (self.readonly_badge) |b| b.hide();
        return;
    }
    const hwnd = self.hwnd orelse return;
    if (self.readonly_badge == null) {
        self.readonly_badge = ReadonlyBadge.create(
            self.app.core_app.alloc,
            self,
            hwnd,
            self.app.hinstance,
        ) catch |err| {
            log.warn("readonly badge create failed err={}", .{err});
            return;
        };
    }
    const config = &self.app.config;
    const pane_bg: color_math.Rgb = self.background_tint orelse .{
        .r = config.background.r,
        .g = config.background.g,
        .b = config.background.b,
    };
    self.readonly_badge.?.update(self.scale, pane_bg);
}

fn keyStateWindowInUse(ctx: *anyopaque) bool {
    const self: *Surface = @ptrCast(@alignCast(ctx));
    return self.parent_window.inUse();
}

/// Move a shown dim to the path the read-only badge needs, then stack it
/// over the pane's chrome (T2335).
fn syncDimToBadge(self: *Surface) void {
    const d = self.dim_overlay orelse return;
    if (d.setCoversPopups(self.readonlyBadgeWanted())) _ = d.reshow();
    self.seatDimOverChrome();
}

/// Show, reposition or hide this pane's key-state pill to match
/// `key_state_model` (T446).
///
/// Driven from the STATE rather than from the `.key_sequence` / `.key_table`
/// actions, for the reason `updateReadonlyBadge` documents: an action-only
/// path marks the pane once and then lets the popup drift away from the pane
/// it is glued to across a tab switch, a divider drag, a DPI change or a
/// window move. Idempotent and cheap — a pane with no pending keys and no
/// active table pays one `isEmpty` test.
pub fn updateKeyStateIndicator(self: *Surface) void {
    if (self.key_state_model.isEmpty()) {
        if (self.key_state_indicator) |k| k.hide();
        return;
    }
    const hwnd = self.hwnd orelse return;
    if (self.key_state_indicator == null) {
        self.key_state_indicator = KeyStateIndicator.create(
            self.app.core_app.alloc,
            hwnd,
            self.app.hinstance,
        ) catch |err| {
            log.warn("key state indicator create failed err={}", .{err});
            return;
        };
        self.key_state_indicator.?.grid_band = &self.grid_band;
        // The dots turn only in the window in use (T2997, T2909). Asked on
        // each tick through the back-pointer, which follows a pane moved to
        // another window (T1538).
        self.key_state_indicator.?.in_use = .{ .ctx = self, .f = keyStateWindowInUse };
    }
    const config = &self.app.config;
    const pane_bg: color_math.Rgb = self.background_tint orelse .{
        .r = config.background.r,
        .g = config.background.g,
        .b = config.background.b,
    };
    self.key_state_indicator.?.update(self.scale, pane_bg, &self.key_state_model);
    // Mac keeps the pill above the dim (T2335).
    self.seatDimOverChrome();
}

/// Re-check the z-order of every layered popup this pane owns and heal any
/// stray `WS_EX_TOPMOST` another process left behind (T142). A no-op in the
/// normal case; see `overlay_zorder.zig`. Rides window activation as well as
/// the layout path, because the moment the defect is VISIBLE — a background
/// window's banner over the foreground — is an activation change, and a
/// window nobody resizes would otherwise stay broken.
pub fn healOverlayZOrders(self: *Surface) void {
    const owner = self.hwnd orelse return;
    inline for (overlay_fields) |name| {
        if (@field(self, name)) |o| w32.healOverlayZOrder(o.hwnd, owner);
    }
    // The hovered-URL bubble belongs on this list too (T180). It was left out
    // of T142 as a "short-lived popup", but only its VISIBILITY is short-lived:
    // the HWND is created on the first link hover and lives until the surface
    // is destroyed, so a stray topmost on it outlives every hover that follows.
    if (self.link_preview_hwnd) |h| w32.healOverlayZOrder(h, owner);
}

/// Every layered popup this pane owns (T2012): the one list both the z-order
/// heal above and `hideOverlays` below walk, so an overlay that is healed is
/// also hidden. Each is a separate top-level window owned by the surface
/// HWND (`overlay_zorder.zig` says why), and hiding an OWNER does not hide
/// the windows it owns - only minimizing does. A new overlay type joins this
/// list or the "every pane overlay is listed" test below fails.
const overlay_fields = .{
    "banner_overlay",
    "dim_overlay",
    "bell_border",
    "readonly_badge",
    "key_state_indicator",
    "scrollbar",
};

/// How many of this pane's popups are on screen (T3192): what the debug
/// `workspaces` seam reports, so a test can see a parked workspace left
/// nothing floating over the one that took the window. The same list
/// `hideOverlays` walks, plus its plain-HWND popups.
pub fn overlaysShown(self: *const Surface) usize {
    var n: usize = 0;
    inline for (overlay_fields) |name| {
        if (@field(self, name)) |o| {
            if (w32.IsWindowVisible(o.hwnd) != 0) n += 1;
        }
    }
    // A banner on the composition path (T2559) is a layer in the pane's own
    // visual, its popup hidden: it is on screen when its pane is.
    if (self.banner_overlay) |b| {
        if (b.on_visual and w32.IsWindowVisible(b.hwnd) == 0 and w32.IsWindowVisible(b.owner) != 0) n += 1;
    }
    inline for (.{ "link_preview_hwnd", "search_hwnd", "palette_hwnd" }) |name| {
        if (@field(self, name)) |h| {
            if (w32.IsWindowVisible(h) != 0) n += 1;
        }
    }
    return n;
}

/// Take every popup this pane owns off screen NOW (T2012). For a pane that
/// left the layout while staying alive - a close parked for `undo-timeout`
/// (T1825) - nothing else will: the overlay passes walk the tab trees, and
/// the pane is no longer in one, so its banner stood over the neighbour that
/// took its space until the undo expired and `deinit` destroyed it. Hiding
/// goes through each overlay's own `hide` so its shown-cache knows; coming
/// back into a tree, the next layout pass re-shows whichever still apply.
/// Window thread: bring this pane's visual in the window's tree in line
/// with what the renderer published and where the child window sits
/// (T2553). Runs on every move of the child window and on every publish or
/// retract; cheap when nothing changed but the position.
pub fn syncTreeVisual(self: *Surface) void {
    const hwnd = self.hwnd orelse return;
    const win = self.parent_window;
    const top = win.hwnd orelse return;
    const gen = self.comp_tree_slot.currentGeneration();
    const host: ?*chrome_comp.Host = if (win.chrome_host) |*h| h else null;
    if (self.tree_visual != null) {
        const stale_host = host == null or host.?.epoch != self.tree_epoch;
        if (stale_host or self.tree_gen != gen) self.dropTreeVisual();
    }
    const h = host orelse {
        // A handle with no host to adopt it: the renderer falls back.
        if (self.comp_tree_slot.published()) self.comp_tree_slot.refuse();
        return;
    };
    if (self.tree_visual == null) {
        const got = self.comp_tree_slot.adopt(h, chrome_comp.Host.paneAdopt) orelse return;
        const vis = got.result catch |err| {
            const f = chrome_comp.Host.lastFailure();
            log.warn("pane visual adopt failed ({}) at {s}: hr=0x{x:0>8}; pane falls back to its own target", .{ err, f.stage, chrome_comp.hex(f.hr) });
            self.comp_tree_slot.refuse();
            return;
        };
        self.tree_visual = vis;
        self.tree_gen = got.gen;
        self.tree_epoch = h.epoch;
        if (pane_floor.wanted(h, pane_floor.enabled())) self.tree_floor = pane_floor.make(h, hwnd) catch blk: {
            const f = pane_floor.lastFailure();
            log.warn("pane floor failed at {s}: hr=0x{x:0>8}; a moving edge may show black", .{ f.stage, f.hr });
            break :blk null;
        };
        // The overlays hang under this visual, on the window's device
        // (T2562), so a compositor move of the pane carries them with it.
        // The presenter publishes no tree of its own in this mode. The
        // window's context needs no multithread guard: the overlays, like
        // the host, live on this thread.
        self.comp_overlay_slot.publish(.{ .dcomp = h.dcomp, .context = h.context, .root = vis }, comp_overlay.RefOps.com);
        comp_overlay.notify(hwnd);
        // A new pane under its arrival glide is held unseen (T4580).
        @import("pane_arrival_comp.zig").adopted(win, self);
    }
    // The pane's own style bit, not `IsWindowVisible`: a window not yet
    // shown would read every pane hidden (the dim pass's reason, T2185).
    const shown = w32.GetWindowLongW(hwnd, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE != 0;
    var pts: [2]w32.POINT = undefined;
    if (self.tree_glide_at) |g| {
        pts = .{ .{ .x = g.left, .y = g.top }, .{ .x = g.right, .y = g.bottom } };
    } else {
        var rc: w32.RECT = undefined;
        if (w32.GetClientRect(hwnd, &rc) == 0) return;
        pts = .{ .{ .x = rc.left, .y = rc.top }, .{ .x = rc.right, .y = rc.bottom } };
        _ = w32.MapWindowPoints(hwnd, top, &pts, 2);
    }
    // A glide the compositor runs carries the visual until it lands (T2572).
    if (self.tree_glide_at == null) self.tree_glide_decl = null;
    if (self.tree_glide_decl != null) return;
    // T4016: the frame lab's planted `place` hold - the visual keeps the
    // placement it had while the window moves on (`lab_plant.zig`). The
    // next move after the hold writes the real one.
    if (lab_plant.placeHeld()) return;
    const at = self.treePlacement(.{ .left = pts[0].x, .top = pts[0].y, .right = pts[1].x, .bottom = pts[1].y }, shown);
    // A divider drag's composition thread shares the device (T2770): this
    // write and its commit hold its lock, whoever on this thread asked.
    const cdt = win.comp_drag_thread;
    const take = if (cdt) |t| !t.lockedByMe() else false;
    if (take) cdt.?.acquire();
    defer if (take) cdt.?.release();
    // The thread's next tick writes its pose again over this one.
    defer if (cdt) |t| t.invalidate();
    h.panePlace(self.tree_visual.?, at.x, at.y, comp_tree.clip(at, @intCast(self.gridBand()), self.tree_shape), &self.tree_clip, self.treeShadowRide(h)) catch {
        const f = chrome_comp.Host.lastFailure();
        log.warn("pane visual place failed at {s}: hr=0x{x:0>8}", .{ f.stage, chrome_comp.hex(f.hr) });
    };
}

/// The shadow riding with this pane's visual (T2741), when it is up under
/// `h`'s current desk and placed once.
fn treeShadowRide(self: *Surface, h: *chrome_comp.Host) ?chrome_comp.ShadowRide {
    const d = self.tree_shadow_d orelse return null;
    if (self.tree_shadow_epoch != h.epoch or !h.shadowCurrent(&self.tree_shadow)) return null;
    return .{ .sv = &self.tree_shadow, .dx = d[0], .dy = d[1] };
}

/// What `syncTreeShadow` put up (T2793): nothing (the desk bakes the card
/// whole), the card's shadow alone (the desk lays its body), or the whole
/// card (the desk leaves it out).
pub const TreeShadowRide = enum { off, shadow, whole };

/// Window thread, from the desk paint: put this pane's card shadow on the
/// compositor (T2741) - `card` and `others` in the desk's own pixels (the
/// content area's), `others` every card the layer must keep off, the pane's
/// own among them or not. True when it is up, so the desk composes this card
/// without its shadow; false when it cannot be (no tree visual, no shadow
/// layer on the host, a failed step), and the desk keeps baking it.
///
/// The layer is rendered at the full share and faded to the card's share
/// by opacity (T2740's probe: within 4 levels), so a card trading its shadow
/// for its strip's renders nothing per frame. It is re-rendered only when
/// its size, the style, or a neighbour's place next to it changes - and on
/// a glide not for the neighbours, which move past it: it keeps the mask it
/// had, and the paint that lands it renders the true one.
///
/// `whole` (T2793): the caller has checked that every pixel of the card is
/// the layer's to lay (solid style, glow layers on, full share, no busy
/// light), so the layer carries the card's body too - fill, rim and edge
/// over its shadow - at full opacity, and `.whole` tells the desk to leave
/// the card out. A glass body (T2833) is composed over `desk`, where the
/// card lies on it: without one it answers `.shadow`. Being a picture of
/// that place, it is a new one wherever the card moves to - so a glide keeps
/// the one it had, as it keeps its mask, and lets the desk it passes over
/// show through the sheet (`shadow_layer.renderGlassBody`).
pub fn syncTreeShadow(
    self: *Surface,
    alloc: std.mem.Allocator,
    card: pane_elevation.Card,
    others: []const pane_elevation.Card,
    style: pane_elevation.CardStyle,
    whole: bool,
    desk: ?shadow_layer.Desk,
) TreeShadowRide {
    const h: *chrome_comp.Host = if (self.parent_window.chrome_host) |*host| host else {
        self.dropTreeShadow();
        return .off;
    };
    if (self.tree_visual == null or !h.shadowAvailable()) {
        self.dropTreeShadow();
        return .off;
    }
    // A rebuilt host's tree no longer holds it: only the references go.
    if (self.tree_shadow.live() and self.tree_shadow_epoch != h.epoch) {
        chrome_comp.Host.releaseShadow(&self.tree_shadow);
        self.tree_shadow_key = null;
        self.tree_shadow_d = null;
    }
    const share = std.math.clamp(card.shadow, 0, 1);
    var full = card;
    full.shadow = 1;
    var key = (if (whole) shadow_layer.Key.withBodyOver(full, style, others, desk) else null) orelse
        shadow_layer.Key.masked(full, style, others);
    const gliding = self.tree_glide_at != null;
    if (gliding) if (self.tree_shadow_key) |old| {
        var same = old;
        same.mask = key.mask;
        // And a glass body's place on the desk (T2833).
        if (same.body) |*sb| if (key.body) |kb| if (sb.glass) |*sg| if (kb.glass) |kg| {
            sg.x = kg.x;
            sg.y = kg.y;
        };
        if (std.meta.eql(same, key)) key = old;
    };
    const fresh = !h.shadowCurrent(&self.tree_shadow) or self.tree_shadow_key == null or !std.meta.eql(self.tree_shadow_key.?, key);
    if (fresh and tree_shadow_keep.reuse(&self.tree_shadow_kept, h, &self.tree_shadow, key)) {
        self.tree_shadow_key = key;
        self.tree_shadow_epoch = h.epoch;
    } else if (fresh) {
        var layer = (shadow_layer.renderKeyOver(alloc, key, style, null, desk) catch null) orelse {
            self.dropTreeShadow();
            return .off;
        };
        defer layer.deinit(alloc);
        h.shadowUpload(&self.tree_shadow, layer.px, layer.w, layer.h) catch {
            const f = chrome_comp.Host.lastFailure();
            log.warn("pane shadow visual failed at {s}: hr=0x{x:0>8}; the desk keeps its shadow", .{ f.stage, chrome_comp.hex(f.hr) });
            self.dropTreeShadow();
            return .off;
        };
        self.tree_shadow_key = key;
        self.tree_shadow_epoch = h.epoch;
        log.debug("pane shadow visual rendered {d}x{d} share={d:.2} mask={d} body={}", .{ layer.w, layer.h, share, key.mask.n, key.body != null });
    }
    const reach: f32 = @floatFromInt(pane_elevation.shadowReachPx(style.scale));
    const origin = [2]f32{ @as(f32, @floatFromInt(card.left)) - reach, @as(f32, @floatFromInt(card.top)) - reach };
    // Its offset from the pane visual's: read at rest, where the card and
    // the window it is drawn from agree. A glide moves both together, so it
    // keeps the one it had.
    if (!gliding or self.tree_shadow_d == null) {
        if (self.treeRestAt()) |at| {
            self.tree_shadow_d = .{ origin[0] - @as(f32, @floatFromInt(at.x)), origin[1] - @as(f32, @floatFromInt(at.y)) };
        }
    }
    // A glide the compositor runs carries it; otherwise it goes where the
    // card is now.
    const place: ?[2]f32 = if (self.tree_glide_decl != null) null else origin;
    // A body is the card itself, which never fades with its shadow's share.
    const opacity: f32 = if (key.body != null) 1 else share;
    h.shadowShow(&self.tree_shadow, opacity, place) catch {
        const f = chrome_comp.Host.lastFailure();
        log.warn("pane shadow visual show failed at {s}: hr=0x{x:0>8}; the desk keeps its shadow", .{ f.stage, chrome_comp.hex(f.hr) });
        self.dropTreeShadow();
        return .off;
    };
    return if (key.body != null) .whole else .shadow;
}

/// Window thread: take this pane's card shadow off the compositor (T2741),
/// so the desk bakes it again from the next compose.
pub fn dropTreeShadow(self: *Surface) void {
    self.tree_shadow_key = null;
    self.tree_shadow_d = null;
    if (!self.tree_shadow.live()) return;
    if (self.parent_window.chrome_host) |*h| {
        if (h.epoch == self.tree_shadow_epoch) return h.shadowDrop(&self.tree_shadow);
    }
    chrome_comp.Host.releaseShadow(&self.tree_shadow);
}

/// Whether this pane's card shadow is on the compositor (T2741).
pub fn treeShadowLive(self: *const Surface) bool {
    return self.tree_shadow.live();
}

/// Where the pane visual sits with the child window where it is now (no
/// glide): `syncTreeVisual`'s placement.
fn treeRestAt(self: *Surface) ?comp_tree.Placement {
    const hwnd = self.hwnd orelse return null;
    const top = self.parent_window.hwnd orelse return null;
    var rc: w32.RECT = undefined;
    if (w32.GetClientRect(hwnd, &rc) == 0) return null;
    var pts = [2]w32.POINT{ .{ .x = rc.left, .y = rc.top }, .{ .x = rc.right, .y = rc.bottom } };
    _ = w32.MapWindowPoints(hwnd, top, &pts, 2);
    return self.treePlacement(.{ .left = pts[0].x, .top = pts[0].y, .right = pts[1].x, .bottom = pts[1].y }, true);
}

/// Where the visual of a pane window at `win` (top-level client pixels)
/// goes: the swap chain holds the grid, which sits below the banner band the
/// window spans (T2566).
fn treePlacement(self: *Surface, win: w32.RECT, shown: bool) comp_tree.Placement {
    const band: i32 = @intCast(self.gridBand());
    return comp_tree.placement(win.left, win.top + band, win.right - win.left, @max(win.bottom - win.top - band, 1), shown);
}

/// A glide declared to the compositor (`tree_glide_decl`, T2572).
const TreeGlide = struct {
    t0: std.time.Instant,
    from: comp_tree.Pose,
    to: comp_tree.Pose,
    dist: f32,
    tau_s: f64,

    /// Where the compositor has the visual now: the exact path its cubics
    /// stand in for.
    fn reached(self: TreeGlide, now: std.time.Instant) comp_tree.Pose {
        const t_s = @as(f64, @floatFromInt(now.since(self.t0))) / std.time.ns_per_s;
        const f = comp_overlay.followerAt(self.dist, self.tau_s, pane_stack_slide.snap_px, t_s);
        return comp_tree.Pose.lerp(self.from, self.to, @floatCast(f));
    }
};

/// The visual's offset and clip for a pane window at `win` cut to `shape`.
fn treePose(self: *Surface, win: w32.RECT, shape: comp_tree.Shape) comp_tree.Pose {
    const at = self.treePlacement(win, true);
    return comp_tree.Pose.of(at, comp_tree.clip(at, @intCast(self.gridBand()), shape));
}

/// Window thread: one stack-glide frame for this pane's visual (T2572). The
/// glide has the pane at `now` cut to `now_shape`, on its way to `land` cut
/// to `land_shape` (top-level client pixels, shapes in the window's own) on
/// the follower of time constant `tau_ms`. The first frame hands that whole
/// path to the compositor, and a later one only when the landing has moved
/// (a drag reshaping the row), from wherever the running glide has got to -
/// so the visual moves on through a busy window thread. Where the compositor
/// cannot take it, the visual is placed at `now`, as T2571's frames do.
pub fn glideTreeTo(self: *Surface, now: w32.RECT, now_shape: comp_tree.Shape, land: w32.RECT, land_shape: comp_tree.Shape, tau_ms: f64) void {
    self.tree_glide_at = now;
    if (self.declareTreeGlide(now, now_shape, land, land_shape, tau_ms)) return;
    self.tree_glide_decl = null;
    if (self.tree_visual != null) self.syncTreeVisual();
}

fn declareTreeGlide(self: *Surface, now: w32.RECT, now_shape: comp_tree.Shape, land: w32.RECT, land_shape: comp_tree.Shape, tau_ms: f64) bool {
    const vis = self.tree_visual orelse return false;
    // A hidden pane's visual shows nothing, and its frames keep it so.
    const hwnd = self.hwnd orelse return false;
    if (w32.GetWindowLongW(hwnd, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE == 0) return false;
    const h = if (self.parent_window.chrome_host) |*host| host else return false;
    if (h.epoch != self.tree_epoch or self.tree_gen != self.comp_tree_slot.currentGeneration()) return false;
    const to = self.treePose(land, land_shape);
    const t = std.time.Instant.now() catch return false;
    const retarget = self.tree_glide_decl != null;
    if (self.tree_glide_decl) |d| if (std.meta.eql(d.to, to)) return true;
    // A retarget starts from where the compositor has the visual; a new
    // glide from where this frame has it.
    const from = if (self.tree_glide_decl) |d| d.reached(t) else self.treePose(now, now_shape);
    const dist = comp_tree.Pose.distance(from, to);
    const tau_s = tau_ms / 1000.0;
    var segs: [comp_overlay.follower_segments]comp_overlay.Cubic = undefined;
    const span_s = comp_overlay.fitFollower(dist, tau_s, pane_stack_slide.snap_px, &segs);
    if (span_s <= 0) return false;
    // The card's shadow rides the same curve in the same commit (T2741).
    const ride = self.treeShadowRide(h);
    h.paneGlide(vis, from, to, &segs, span_s, &self.tree_clip, ride) catch {
        const f = chrome_comp.Host.lastFailure();
        log.warn("pane visual glide failed at {s}: hr=0x{x:0>8}; frames place it", .{ f.stage, chrome_comp.hex(f.hr) });
        return false;
    };
    self.tree_glide_decl = .{ .t0 = t, .from = from, .to = to, .dist = dist, .tau_s = tau_s };
    // T2480: stamp the commit that carries this path up.
    chrome_comp.stamp_next_commit = true;
    // The on-screen oracle reads this (comp-glide-hold-onscreen.ps1).
    log.debug("pane visual glide declared from={d:.1},{d:.1} to={d:.1},{d:.1} clip_right={d:.1}->{d:.1} span_ms={d:.0} retarget={} shadow={}", .{ from.x, from.y, to.x, to.y, from.clip.right, to.clip.right, span_s * 1000, retarget, ride != null });
    return true;
}

/// Window thread: a drag move's compositor write (T2769) - this pane's visual
/// drawn at `at` (top-level client pixels, where the layout is about to put
/// its window), its card shape carried to that size, ahead of the layout pass
/// that moves the window there. The caller holds the host's batch, so every
/// pane of the move goes up in one commit; the pass's `placeLeaf` lands the
/// visual over its window again, and its cut sets the true shape. Until the
/// pane's resize lands its swap chain is the size it was, so a pane that grew
/// shows desk past its old edge, never a stretched grid.
pub fn preplaceTreeAt(self: *Surface, at: w32.RECT) void {
    if (self.tree_visual == null) return;
    const hwnd = self.hwnd orelse return;
    var rc: w32.RECT = undefined;
    if (w32.GetClientRect(hwnd, &rc) == 0) return;
    self.tree_shape = comp_drag.reshape(self.tree_shape, rc.right - rc.left, rc.bottom - rc.top, at.right - at.left, at.bottom - at.top);
    self.tree_glide_at = at;
    self.syncTreeVisual();
}

/// What the drag's composition thread needs to move this pane's visual
/// (T2770), as `preplaceTreeAt` just put it: the visual, its rounded clip
/// object, the shadow riding with it, and the pose it is at.
pub const CompDragPane = struct {
    vis: chrome_comp.Obj,
    rounded: ?chrome_comp.Obj,
    shadow: ?chrome_comp.Obj,
    sdx: f32,
    sdy: f32,
    pose: comp_tree.Pose,
    /// The placement's size (the visual's own pixels, banner band out).
    w: i32,
    h: i32,
};

/// Window thread: this pane's `CompDragPane` at its preplaced slot, or null
/// when it has no visual or no preplaced slot. No references taken.
pub fn compDragPane(self: *Surface) ?CompDragPane {
    const vis = self.tree_visual orelse return null;
    const at = self.tree_glide_at orelse return null;
    const h = if (self.parent_window.chrome_host) |*host| host else return null;
    const ride = self.treeShadowRide(h);
    const place = self.treePlacement(at, true);
    return .{
        .vis = vis,
        .rounded = self.tree_clip,
        .shadow = if (ride) |r| r.sv.visual else null,
        .sdx = if (ride) |r| r.dx else 0,
        .sdy = if (ride) |r| r.dy else 0,
        .pose = self.treePose(at, self.tree_shape),
        .w = place.w,
        .h = place.h,
    };
}

/// Window thread: the drag's composition thread moved this pane's shadow
/// behind the host's back (T2770), so its remembered offset is unknown and
/// the next placement must go out.
pub fn compDragForgetShadow(self: *Surface) void {
    self.tree_shadow.x = std.math.nan(f32);
    self.tree_shadow.y = std.math.nan(f32);
}

/// Window thread: draw this pane's visual at `at` (top-level client pixels)
/// while its child window stays where it is, or (null) over the window again
/// (T2571).
pub fn setTreeGlideAt(self: *Surface, at: ?w32.RECT) void {
    if (std.meta.eql(self.tree_glide_at, at)) return;
    self.tree_glide_at = at;
    if (self.tree_visual != null) self.syncTreeVisual();
}

/// Window thread: the card shape the window path just gave this pane's
/// window (T2570). A tree visual takes it as its clip at once; a pane on its
/// own target keeps it for when it is adopted.
pub fn setTreeShape(self: *Surface, shape: comp_tree.Shape) void {
    if (std.meta.eql(self.tree_shape, shape)) return;
    self.tree_shape = shape;
    // The on-screen oracle reads this (comp-present-onscreen.ps1 tree arms).
    if (shape.rect) |r| {
        log.debug("pane visual shape {d},{d}-{d},{d} radius={d:.1} square_top={}", .{ r.left, r.top, r.right, r.bottom, shape.radius, shape.square_top });
    } else log.debug("pane visual shape none", .{});
    if (self.tree_visual != null) self.syncTreeVisual();
}

/// Window thread: give this pane's own swap-chain visual the card `shape`
/// (window pixels) while a divider drag holds its window region off (T2933).
/// The visual sits `band` px down the window (`Presenter.setBand`), and its
/// clip is in its own pixels. False: there is no visual to clip (a SwapBuffers
/// pane), and the caller keeps cutting the region.
pub fn setDragCardClip(self: *Surface, shape: comp_tree.Shape) bool {
    if (self.tree_visual != null) return false;
    const r = shape.rect orelse return false;
    const band: f32 = @floatFromInt(self.gridBand());
    return self.drag_card_clip.apply(
        &self.comp_overlay_slot,
        @floatFromInt(r.left),
        @as(f32, @floatFromInt(r.top)) - band,
        @floatFromInt(r.right),
        @as(f32, @floatFromInt(r.bottom)) - band,
        shape.radius,
        shape.square_top,
    );
}

/// Window thread: the drag is over and the window region is back (T2933).
pub fn clearDragCardClip(self: *Surface) void {
    self.drag_card_clip.clear();
}

/// Window thread: take this pane's visual out of the window's tree. A host
/// rebuilt since the adopt no longer holds it, so only the reference goes.
pub fn dropTreeVisual(self: *Surface) void {
    self.dropTreeShadow();
    const vis = self.tree_visual orelse return;
    self.tree_visual = null;
    self.tree_glide_decl = null;
    if (self.tree_floor) |f| {
        self.tree_floor = null;
        const live = if (self.parent_window.chrome_host) |*h| (if (h.epoch == self.tree_epoch) h else null) else null;
        pane_floor.drop(f, live);
    }
    // The visual holds its own reference to a clip it was given.
    if (self.tree_clip) |c| chrome_comp.Host.releaseRef(c);
    self.tree_clip = null;
    // Its overlay tree goes with it (T2562); the overlays re-sync on the
    // posted message, onto whatever is published next or back to popups.
    if (self.comp_overlay_slot.retractRoot(vis, comp_overlay.RefOps.com)) {
        if (self.hwnd) |hwnd| comp_overlay.notify(hwnd);
    }
    if (self.parent_window.chrome_host) |*h| {
        if (h.epoch == self.tree_epoch) return h.paneDrop(vis);
    }
    const F = *const fn (*anyopaque) callconv(.winapi) u32;
    const vtbl: *const [*]const *const anyopaque = @ptrCast(@alignCast(vis));
    _ = @as(F, @ptrCast(vtbl.*[2]))(vis);
}

pub fn hideOverlays(self: *Surface) void {
    inline for (overlay_fields) |name| {
        if (@field(self, name)) |o| o.hide();
    }
    // The plain-HWND popups: the hovered-URL bubble, and an open search bar or
    // command palette. Hidden directly rather than through
    // `setSearchActive(false)` / `setCommandPaletteActive(false)`, which would
    // hand keyboard focus to the pane that is leaving; one that was open
    // stays hidden after an undo until it is opened again.
    inline for (.{ "link_preview_hwnd", "search_hwnd", "palette_hwnd" }) |name| {
        if (@field(self, name)) |h| _ = w32.ShowWindow(h, w32.SW_HIDE);
    }
}

/// Every popup HWND this pane has made (T3202): the overlays, the banner's
/// frozen copy, the key-state tooltip's host and the plain-HWND popups. All of
/// them are owned by the pane's TOP-LEVEL window, not the pane
/// (`w32.reownPopup` says why), so this is the list a pane walks when it
/// changes window.
pub fn eachPopup(self: *const Surface, ctx: anytype, comptime f: fn (@TypeOf(ctx), w32.HWND) void) void {
    inline for (overlay_fields) |name| {
        if (@field(self, name)) |o| f(ctx, o.hwnd);
    }
    if (self.banner_overlay) |b| if (b.freeze.hwnd) |h| f(ctx, h);
    inline for (.{ "link_preview_hwnd", "search_hwnd", "palette_hwnd" }) |name| {
        if (@field(self, name)) |h| f(ctx, h);
    }
}

test "every pane overlay is listed in overlay_fields (T2012)" {
    // An overlay here is a `?*T` field whose `T` carries both an `owner` and an
    // `hwnd` HWND - the shape of every layered pane popup. One that is missing
    // from the list is never hidden when its pane leaves the layout.
    inline for (@typeInfo(Surface).@"struct".fields) |f| {
        const info = @typeInfo(f.type);
        if (info != .optional) continue;
        const ptr = @typeInfo(info.optional.child);
        if (ptr != .pointer) continue;
        const T = ptr.pointer.child;
        if (@typeInfo(T) != .@"struct") continue;
        if (!@hasField(T, "owner") or !@hasField(T, "hwnd")) continue;
        comptime var listed = false;
        inline for (overlay_fields) |name| {
            if (comptime std.mem.eql(u8, name, f.name)) listed = true;
        }
        if (!listed) {
            std.debug.print("Surface.{s} is a pane overlay missing from overlay_fields\n", .{f.name});
            return error.OverlayNotListed;
        }
    }
}

/// Set (or clear, with null/empty text) this pane's sticky banner (T35).
/// Reached from the `.pane_banner` apprt action (OSC 7778 / core routing)
/// and the `+set-banner` IPC verb. Stores the raw markdown source so the
/// banner editor can prefill it, and drives the overlay strip.
pub fn setPaneBanner(self: *Surface, text: ?[]const u8) void {
    const alloc = self.app.core_app.alloc;

    if (self.banner_text) |old| {
        alloc.free(old);
        self.banner_text = null;
    }

    // T422: the banner is persisted per pane in the session-layout manifest, and
    // nothing else in a banner change touches the topology — so without this the
    // manifest only learns about it if some unrelated mutation happens to write
    // afterwards. A banner set hours before a crash has to be on disk.
    self.app.markLayoutDirty();

    const t = text orelse "";
    // T4274: news only while the header hides it; a cleared banner has none.
    const was_unseen = self.banner_unseen;
    self.banner_unseen = t.len > 0 and self.bannerHidden();
    if (was_unseen != self.banner_unseen or self.parent_window.paneHeaderOn())
        self.parent_window.repaintRearrangeHeaders();
    if (t.len == 0) {
        if (self.banner_overlay) |b| {
            b.destroy();
            self.banner_overlay = null;
            // Give the vacated strip band back to the terminal (T101).
            self.parent_window.layoutSplits();
        }
        return;
    }

    self.banner_text = alloc.dupeZ(u8, t) catch null;

    const hwnd = self.hwnd orelse return;
    if (self.banner_overlay == null) {
        self.banner_overlay = BannerOverlay.create(
            alloc,
            self,
            hwnd,
            self.app.hinstance,
        ) catch |err| {
            log.warn("banner overlay create failed err={}", .{err});
            return;
        };
    }
    const overlay = self.banner_overlay.?;
    overlay.setText(t);
    self.refreshBannerColors();
    // Re-run the split layout so the terminal band shrinks by the strip
    // height (T101 — the strip must sit ABOVE the grid, not over it).
    // The layout pass repositions the overlay via updatePaneBanners.
    self.parent_window.layoutSplits();
}

/// Height the window layout must reserve above this pane's terminal for
/// the sticky banner strip (T101), clamped to the pane slot. Records the
/// reservation on the overlay so updatePosition glues the strip into the
/// reserved band. 0 when no banner is set.
///
/// `slot_w` is the pane slot's width, fed down so the banner's tables size
/// their columns to the pane and re-measure on every resize (T123).
pub fn bannerLayoutInset(self: *Surface, slot_w: i32, slot_h: i32) i32 {
    // T2515: the layout runs for every pane of the window it is in now.
    self.window_translucent.store(self.parent_window.translucent, .release);
    const overlay = self.banner_overlay orelse {
        self.setGridBand(0);
        return 0;
    };
    // Hidden under the pane header (T4274): no band. Follows the setting and
    // the pane's shown state on every pass, so a settings flip lands here; a
    // toggle has already set it, with its animation.
    overlay.setHidden(self.bannerHidden(), false);
    // On whole grid rows (T2707), so the pane's last row holds still.
    const inset = overlay.reservedInset(self.scale, slot_w, slot_h);
    overlay.inset = inset;
    self.setGridBand(banner_layout.gridBand(inset, self.spans_banner_band));
    return inset;
}

/// Whether this pane's banner is hidden under its header now (T4274): the
/// header is on and the (i) has not shown it; or a hero tab's with the
/// header off, which shows no banner (T4542, Mac `HeroPaneView`).
pub fn bannerHidden(self: *const Surface) bool {
    const w = self.parent_window;
    if (!w.paneHeaderOn()) return w.paneHeaderInHero();
    return !self.banner_shown;
}

/// The pane header's (i) (T4274, Mac `PaneHeaderCommands.toggleBanner`):
/// show the banner, or hide it again. The terminal resizes once, behind the
/// banner's frozen-frame glide; showing clears the dot.
pub fn toggleBannerShown(self: *Surface) void {
    self.banner_shown = !self.banner_shown;
    if (self.banner_shown) self.banner_unseen = false;
    log.info("pane banner shown={}", .{self.banner_shown});
    self.app.markLayoutDirty();
    if (self.banner_overlay) |b| b.setHidden(self.bannerHidden(), true);
    self.parent_window.repaintRearrangeHeaders();
}

/// How far the layout moves this pane's window down for a band `inset` px
/// tall (T2566): all of it, or none when the window spans the band.
/// The band `bannerLayoutInset` last reserved for this pane (T3987), with no
/// re-measure: re-measuring at another width re-wraps the banner, moves the
/// grid band and invalidates the strip. 0 with no banner.
pub fn bannerCommittedInset(self: *const Surface) i32 {
    const overlay = self.banner_overlay orelse return 0;
    return overlay.inset;
}

pub fn bannerWindowOffset(self: *const Surface, inset: i32) i32 {
    return banner_layout.windowOffset(inset, self.spans_banner_band);
}

/// The px the grid sits below this window's top (T2566). Any thread.
pub fn gridBand(self: *const Surface) u32 {
    return self.grid_band.load(.acquire);
}

fn setGridBand(self: *Surface, band: u32) void {
    if (self.grid_band.swap(band, .acq_rel) != band) self.grid_band_dirty = true;
}

/// After a layout pass (T2566): a band that changed while the window kept its
/// size got no `WM_SIZE`, so re-run the resize at the size the window has,
/// and move the tree visual below the new band.
pub fn settleGridBand(self: *Surface) void {
    if (!self.grid_band_dirty) return;
    self.grid_band_dirty = false;
    // comp-present.ps1 section H's oracle: a band given back with no resize.
    log.debug("pane grid band settled band={d}", .{self.gridBand()});
    const hwnd = self.hwnd orelse return;
    var rc: w32.RECT = undefined;
    if (w32.GetClientRect(hwnd, &rc) == 0) return;
    const w = rc.right - rc.left;
    const h = rc.bottom - rc.top;
    if (w > 0 and h > 0) self.handleResize(@intCast(w), @intCast(h));
    if (self.tree_visual != null) self.syncTreeVisual();
}

/// Round the banner strip's top corners to the elevated card's curve, or
/// square them (`diameter` 0) - T1851. See `BannerOverlay.setCardCorner`.
pub fn setBannerCardCorner(self: *Surface, diameter: i32) void {
    if (self.banner_overlay) |b| b.setCardCorner(diameter);
}

/// Nest the banner's card in an elevated pane, so its corners are concentric
/// with the pane's (T1900). See `BannerOverlay.setNested`.
pub fn setBannerNested(self: *Surface, nested: bool) void {
    if (self.banner_overlay) |b| b.setNested(nested);
}

/// Put the banner strip on the window's glass, or (null) take it off - T1884.
/// See `BannerOverlay.setGlassDesk`.
pub fn setBannerGlass(self: *Surface, desk: ?BannerOverlay.GlassDesk) void {
    if (self.banner_overlay) |b| b.setGlassDesk(desk);
}

/// Re-derive the banner strip colors from the pane's effective background
/// (per-pane tint or config background). Cheap and idempotent; called on
/// set and from Window.updatePaneBanners so config reloads re-color live.
pub fn refreshBannerColors(self: *Surface) void {
    const overlay = self.banner_overlay orelse return;
    const config = &self.app.config;
    const pane_bg: color_math.Rgb = self.background_tint orelse .{
        .r = config.background.r,
        .g = config.background.g,
        .b = config.background.b,
    };
    overlay.setColors(pane_bg, .{
        .r = config.foreground.r,
        .g = config.foreground.g,
        .b = config.foreground.b,
    });
}

// -----------------------------------------------------------------------
// Hero-mode thumbnail snapshots (T59a). Request/publish run on the GUI
// thread; wanted/acquire/commit run on the renderer thread.
// -----------------------------------------------------------------------

pub const SnapReq = struct { w: u32, h: u32, exact: bool = false };

/// GUI thread: ask the renderer for a thumbnail capture at (w, h) px.
/// Pre-sizes the pixel buffer so the renderer thread never allocates,
/// then wakes the renderer so idle panes still produce a capture (the
/// re-present of the last frame runs the capture hook).
pub fn heroSnapRequest(self: *Surface, w: u32, h: u32) void {
    self.snapRequest(w, h, false);
}

/// GUI thread: ask the renderer for a frame drawn at exactly (w, h) px
/// (T2458), unscaled. Frames at any other size are skipped and the request
/// stays pending, so what lands is the first frame drawn at that size - the
/// one a pane just resized while hidden presents.
pub fn exactSnapRequest(self: *Surface, w: u32, h: u32) void {
    self.snapRequest(w, h, true);
}

/// pane-stack-unfold.ps1 -GridControl's knob (T4017), debug builds only: an
/// opening card takes the first frame drawn at its size whatever grid it
/// holds, and its hidden resize waits on the IO thread's debounce - the
/// shape before T4017, whose carried text re-wrapped after landing.
pub fn exactGridControl(self: *const Surface) bool {
    _ = self;
    if (comptime @import("builtin").mode != .Debug) return false;
    return std.process.hasEnvVarConstant("GHOZTTY_TEST_EXACT_ANY_GRID");
}

fn snapRequest(self: *Surface, w: u32, h: u32, exact: bool) void {
    if (w == 0 or h == 0) return;
    if (!self.core_surface_ready) return;
    {
        self.snap_mutex.lock();
        defer self.snap_mutex.unlock();
        const len: usize = @as(usize, w) * @as(usize, h) * 4;
        if (self.snap_buffer.len != len) {
            const alloc = self.app.core_app.alloc;
            if (self.snap_buffer.len > 0) alloc.free(self.snap_buffer);
            self.snap_buffer = alloc.alloc(u8, len) catch {
                self.snap_buffer = &.{};
                return;
            };
            // hero-mode.ps1's oracle (T3144): a carousel up and quiet
            // allocates none of these per capture.
            log.debug("snap buffer alloc hwnd={?} len={d}", .{ self.hwnd, len });
        }
        self.snap_req_w = w;
        self.snap_req_h = h;
        self.snap_req_exact = exact;
        self.snap_notify_hwnd = self.parent_window.hwnd;
    }
    self.snap_requested.store(true, .release);
    self.core_surface.renderer_thread.wakeup.notify() catch {};
}

/// GUI thread, the carousel heartbeat (T1423): ask for a thumbnail only when
/// `sched` says one is due. The capture itself is a GL readback on this pane's
/// renderer thread, started right after a frame is presented (T2873; it used
/// to sit between drawing and presenting) and collected asynchronously once
/// the GPU has the pixels (T2930; it used to wait for them, which delayed the
/// pane's NEXT frame). It still costs the frame the request wakes, so the
/// schedule keeps it away from a pane being typed into. True when it asked.
pub fn heroSnapTick(
    self: *Surface,
    w: u32,
    h: u32,
    sched: *const hero_snap_schedule.Scheduler,
    now_ms: i64,
) bool {
    if (!sched.shouldCapture(now_ms, .terminal, self.snap_tick_ms, null, false)) return false;
    self.snap_tick_ms = now_ms;
    self.snap_repeating = true;
    self.heroSnapRequest(w, h);
    return true;
}

/// Renderer thread: is a snapshot wanted? One atomic load when idle.
/// See `window_hidden`. Renderer thread.
pub fn windowHidden(self: *const Surface) bool {
    return self.window_hidden.load(.acquire);
}

/// Renderer thread: is the pane's top-level window minimized? A hidden
/// release then keeps the swap chain whole (T3091): the taskbar and Alt+Tab
/// previews of a minimized window are what still show its picture, so only
/// a pane hidden inside a window - a background tab, a parked workspace -
/// shrinks it.
pub fn windowMinimized(self: *const Surface) bool {
    const top = self.parent_window.hwnd orelse return false;
    return w32.IsIconic(top) != 0;
}

pub fn heroSnapWanted(self: *Surface) ?SnapReq {
    if (!self.snap_requested.load(.acquire)) return null;
    self.snap_mutex.lock();
    defer self.snap_mutex.unlock();
    if (self.snap_req_w == 0 or self.snap_req_h == 0) return null;
    return .{ .w = self.snap_req_w, .h = self.snap_req_h, .exact = self.snap_req_exact };
}

/// Renderer thread: a thumbnail readback was just started (T2930).
pub fn heroSnapStarted(self: *Surface) void {
    _ = self.snap_started.fetchAdd(1, .monotonic);
}

/// Renderer thread: lock and return the destination pixel buffer for a
/// capture at (w, h). Returns null (unlocked) if the request changed
/// since heroSnapWanted. On success the mutex STAYS HELD until
/// heroSnapCommit.
pub fn heroSnapAcquire(self: *Surface, w: u32, h: u32) ?[]u8 {
    self.snap_mutex.lock();
    const len: usize = @as(usize, w) * @as(usize, h) * 4;
    if (self.snap_req_w != w or self.snap_req_h != h or
        self.snap_buffer.len != len)
    {
        self.snap_mutex.unlock();
        return null;
    }
    return self.snap_buffer;
}

/// Renderer thread: complete a capture begun with heroSnapAcquire,
/// releasing the mutex. On success, bumps the sequence, clears the
/// request flag, and notifies the GUI thread. On failure the request
/// stays pending so the next frame retries.
pub fn heroSnapCommit(self: *Surface, ok: bool) void {
    const notify: ?w32.HWND = if (ok) self.snap_notify_hwnd else null;
    var seq: u32 = 0;
    if (ok) {
        self.snap_seq +%= 1;
        seq = self.snap_seq;
        self.snap_requested.store(false, .release);
    }
    self.snap_mutex.unlock();
    if (ok and (seq <= 4 or seq % 256 == 0)) {
        // Debug-build oracle for hero-mode.ps1: proves the renderer of a
        // (possibly hidden) pane produced a thumbnail capture. Rate-limited
        // so an hours-long hero session doesn't flood the debug log.
        log.debug("hero snap committed hwnd={?} seq={}", .{ self.hwnd, seq });
    }
    if (notify) |h| {
        _ = w32.PostMessageW(
            h,
            Window.WM_APP_HERO_SNAP,
            @intFromPtr(self.hwnd orelse return),
            0,
        );
    }
}

/// GUI thread: capture this pane's rendered content at (w, h) into `out`
/// (bottom-up BGRA, `w*h*4` bytes) and return once the renderer has delivered
/// it. Debug-only test seam behind the `capture-pane` IPC action (T275); see
/// `pane_capture.zig` for why it exists and what the pixels become.
///
/// It drives the SAME request slot hero mode does, deliberately: there is one
/// GL readback path in this app (`renderer/OpenGL.zig` `captureThumbStart`) and a
/// second one would be a second set of lifetime rules over the same texture.
/// The consequence is that a capture taken while hero mode is running steals
/// that pane's next thumbnail — the carousel simply re-requests on its next
/// 150ms tick, and nothing here runs during a hero session anyway.
///
/// Blocks the GUI thread for up to `timeout_ms`. That is acceptable ONLY
/// because the work happens on the pane's own renderer thread, which needs
/// nothing from the message loop to finish it — the same reason hero mode can
/// keep requesting captures from panes whose window is hidden.
pub fn captureContent(
    self: *Surface,
    w: u32,
    h: u32,
    out: []u8,
    timeout_ms: u64,
) error{ NotReady, WrongSize, Timeout }!void {
    if (w == 0 or h == 0) return error.WrongSize;
    if (out.len != @as(usize, w) * @as(usize, h) * 4) return error.WrongSize;
    if (!self.core_surface_ready) return error.NotReady;

    // The sequence BEFORE the request: a capture is delivered when the seq
    // moves, and comparing against a remembered value rather than against a
    // flag is what makes a stale hero snapshot sitting in the buffer
    // unmistakable for this request's answer.
    const before = seq: {
        self.snap_mutex.lock();
        defer self.snap_mutex.unlock();
        break :seq self.snap_seq;
    };

    self.heroSnapRequest(w, h);

    var waited: u64 = 0;
    const step_ms: u64 = 5;
    while (waited < timeout_ms) : (waited += step_ms) {
        {
            self.snap_mutex.lock();
            defer self.snap_mutex.unlock();
            if (self.snap_seq != before and
                self.snap_req_w == w and self.snap_req_h == h and
                self.snap_buffer.len == out.len)
            {
                @memcpy(out, self.snap_buffer);
                return;
            }
        }
        std.Thread.sleep(step_ms * std.time.ns_per_ms);
    }
    return error.Timeout;
}

/// GUI thread (WM_APP_HERO_SNAP): sync the DIB cache from the snapshot
/// buffer. Returns true if the DIB changed (tile needs a repaint).
pub fn heroSnapPublish(self: *Surface) bool {
    self.snap_mutex.lock();
    defer self.snap_mutex.unlock();
    if (self.snap_seq == self.snap_dib_seq) return false;
    const w: i32 = @intCast(self.snap_req_w);
    const h: i32 = @intCast(self.snap_req_h);
    if (w <= 0 or h <= 0) return false;
    if (self.snap_buffer.len != @as(usize, @intCast(w)) * @as(usize, @intCast(h)) * 4) return false;
    if (self.snap_dib == null or self.snap_dib_w != w or self.snap_dib_h != h) {
        if (self.snap_dib) |dib| _ = w32.DeleteObject(dib);
        self.snap_dib = null;
        self.snap_dib_bits = null;
        var bits: ?*anyopaque = null;
        // Positive height = bottom-up DIB, matching GL's bottom-up
        // ReadPixels order — no flip needed (T58 decision 1).
        const bmi: w32.BITMAPINFO = .{ .bmiHeader = .{ .biWidth = w, .biHeight = h } };
        const dib = w32.CreateDIBSection(null, &bmi, w32.DIB_RGB_COLORS, &bits, null, 0) orelse return false;
        self.snap_dib = dib;
        self.snap_dib_bits = @ptrCast(bits orelse {
            _ = w32.DeleteObject(dib);
            self.snap_dib = null;
            return false;
        });
        self.snap_dib_w = w;
        self.snap_dib_h = h;
    }
    @memcpy(self.snap_dib_bits.?[0..self.snap_buffer.len], self.snap_buffer);
    self.snap_dib_seq = self.snap_seq;
    // The pixels live in the DIB now (T3001): the buffer is only the
    // renderer's landing zone, and a pane-sized one is 4 bytes a pixel kept
    // for nothing. A request already pending keeps it - the renderer is
    // about to write into it - and so does hero mode's repeating capture,
    // which would otherwise allocate and free it every 150 ms (T3144).
    if (!hero_snap_schedule.keepLandingBuffer(self.snap_requested.load(.acquire), self.snap_repeating))
        self.freeSnapBufferLocked();
    return true;
}

/// GUI thread: give back this pane's snapshot pixels - the renderer's
/// landing buffer and the published DIB - and cancel any capture still
/// pending (T3001). After a glide lands, a drag ghost goes, or hero mode
/// ends, nothing reads them, and at pane size they are two full copies of
/// the pane (10 MB at 1400x900, 66 MB at 4K) held until the pane closed.
/// The next request allocates afresh.
pub fn releaseSnapshot(self: *Surface) void {
    self.snap_mutex.lock();
    defer self.snap_mutex.unlock();
    const dib_bytes: usize = if (self.snap_dib != null)
        @as(usize, @intCast(self.snap_dib_w)) * @as(usize, @intCast(self.snap_dib_h)) * 4
    else
        0;
    // The acceptance oracle (stack-fold-slide.ps1): what a landing gave back.
    if (dib_bytes + self.snap_buffer.len > 0) log.debug("pane snapshot released hwnd={?} buffer={d} dib={d}", .{ self.hwnd, self.snap_buffer.len, dib_bytes });
    self.snap_requested.store(false, .release);
    self.snap_req_w = 0;
    self.snap_req_h = 0;
    self.snap_req_exact = false;
    self.snap_repeating = false;
    self.freeSnapBufferLocked();
    // A WM_APP_HERO_SNAP still in the queue finds nothing new to publish.
    self.snap_dib_seq = self.snap_seq;
    if (self.snap_dib) |dib| _ = w32.DeleteObject(dib);
    self.snap_dib = null;
    self.snap_dib_bits = null;
    self.snap_dib_w = 0;
    self.snap_dib_h = 0;
}

fn freeSnapBufferLocked(self: *Surface) void {
    if (self.snap_buffer.len == 0) return;
    self.app.core_app.alloc.free(self.snap_buffer);
    self.snap_buffer = &.{};
}

/// The LOCAL pid of this pane's shell, or 0 when there is none to name.
///
/// Session-persistence panes are remote-backed but LOCAL — their child runs
/// under this box's `ghoztty-agent`, so the agent-reported child pid is a real
/// pid in this machine's process table. A CROSS-MACHINE pane's pid indexes
/// ANOTHER machine's table and is never returned: matching it here would
/// silently name an unrelated local process.
pub fn shellPid(self: *Surface) u32 {
    if (!self.core_surface_ready) return 0;
    switch (self.core_surface.io.backend) {
        .exec => |*exec| {
            const process = exec.subprocess.process orelse return 0;
            return switch (process) {
                .fork_exec => |cmd| if (cmd.pid) |handle| w32.GetProcessId(handle) else 0,
                .flatpak => 0,
            };
        },
        .remote => |*r| {
            if (!r.local) return 0;
            const pid = r.child_pid.load(.acquire);
            if (pid <= 0) return 0;
            return std.math.cast(u32, pid) orelse 0;
        },
    }
}

/// A pane's shell pid together with the machine it is a pid ON. `local = true`
/// means this box; `pid = 0` means the pane has no shell to name.
pub const ShellHost = struct { pid: i64 = 0, local: bool = true };

/// The pane's shell pid ON WHICHEVER MACHINE RUNS IT (T709).
///
/// `shellPid` above answers only for panes whose shell is local, because its
/// caller (`+list --pid`) walks a LOCAL ancestry and a cross-machine pid there
/// would false-match a local process. The activity monitor asks a different
/// question — a panel pointed at machine X wants the pids of the panes whose
/// shells live on X — so it needs the far-side value and a flag saying which
/// side it is. A pane with no shell (a viewer, or one whose agent has not
/// reported a pid yet) answers 0, which attributes nothing.
pub fn shellPidOnHost(self: *Surface) ShellHost {
    if (!self.core_surface_ready) return .{};
    switch (self.core_surface.io.backend) {
        .exec => |*exec| {
            // The app spawned this ConPTY itself, so it is on this box.
            const process = exec.subprocess.process orelse return .{};
            return switch (process) {
                .fork_exec => |cmd| .{
                    .pid = if (cmd.pid) |handle| @intCast(w32.GetProcessId(handle)) else 0,
                    .local = true,
                },
                .flatpak => .{},
            };
        },
        .remote => |*r| {
            const pid = r.child_pid.load(.acquire);
            if (pid <= 0) return .{ .local = r.local };
            return .{ .pid = pid, .local = r.local };
        },
    }
}

/// The pane's shell process's REAL current working directory, read from the
/// OS (T185) — the live answer for shells that never report OSC 7. cmd.exe
/// (and bash, nu, …) call SetCurrentDirectory/chdir on every `cd`, so the
/// PEB value tracks the user where the OSC-7 seed stays frozen at the
/// starting directory forever. Returns null when the shell HAS reported
/// OSC 7 (the cached `pwd` is already live and, for pwsh, the process cwd
/// would be the stale one), when there is no shell pid, or when the read
/// fails — callers then fall back to the cached value. Takes no ghoztty
/// locks (two syscall reads on the shell pid), so it is safe in the
/// `+list` hot path (T111b).
pub fn livePwd(self: *Surface, alloc: Allocator) ?[]u8 {
    if (self.pwd_reported) return null;
    const pid = self.shellPid();
    if (pid == 0) return null;
    return internal_os.process_cwd.fromPid(pid, alloc);
}

/// The shell family a pane launched with `argv` (an explicit argv), `shell`
/// (the agent OPEN's program) or `command` (the configured default) runs
/// (T3754), first one given wins.
fn launchFamily(
    argv: ?[]const []const u8,
    shell: ?[]const u8,
    command: ?configpkg.Command,
) apprt.ipc.shell_family.Family {
    const sf = apprt.ipc.shell_family;
    if (argv) |a| if (a.len > 0) return sf.ofProgram(a[0]);
    if (shell) |s| if (s.len > 0) return sf.ofProgram(s);
    const c = command orelse return .windows;
    return switch (c) {
        .direct => |d| if (d.len > 0) sf.ofProgram(d[0]) else .windows,
        .shell => |s| sf.ofCommandLine(s),
    };
}

/// Whether two `working-directory` values are the SAME value - not merely
/// equal text: an inherited folder is a fresh copy, so pointer identity is
/// what says "nothing replaced the configured one" (T3770).
fn sameWorkingDirectory(a: ?configpkg.Config.WorkingDirectory, b: ?configpkg.Config.WorkingDirectory) bool {
    const x = a orelse return b == null;
    const y = b orelse return false;
    if (std.meta.activeTag(x) != std.meta.activeTag(y)) return false;
    return switch (x) {
        .path => |p| p.ptr == y.path.ptr and p.len == y.path.len,
        else => true,
    };
}

/// T3770: start this pane in its shell's `shell-working-directory`, if one
/// is configured. Called only for a local pane that nothing gave a folder.
/// A Windows shell's folder replaces the configured `working-directory`
/// (unless something was inherited into it); a WSL shell's replaces the
/// default `--cd ~` in its argv.
fn applyShellStartingFolder(self: *Surface, config: *configpkg.Config, wd_untouched: bool) !void {
    const sf = apprt.ipc.shell_folder;
    const values = self.app.config.@"shell-working-directory".list.items;
    // T3906: a WSL pane is not done when there is no per-shell list - its
    // default is `~`, never the `/mnt/c` mirror of its Windows process folder.
    if (values.len == 0 and self.shell_family != .wsl) return;
    const carena = config._arena.?.allocator();

    const command_argv: ?[]const []const u8 = if (config.command) |c| switch (c) {
        .direct => |d| argv: {
            const out = try carena.alloc([]const u8, d.len);
            for (d, 0..) |a, i| out[i] = a;
            break :argv out;
        },
        .shell => |s| try sf.splitCommandLine(carena, s),
    } else null;

    const id: ?sf.Identity = id: {
        if (self.shellSpec()) |spec| break :id sf.ofSpec(spec);
        if (self.remote_command_argv) |a| if (sf.ofArgv(a)) |i| break :id i;
        if (self.remote_shell) |s| if (s.len > 0) break :id sf.ofSpec(s);
        if (command_argv) |a| if (sf.ofArgv(a)) |i| break :id i;
        break :id null;
    };
    const found: ?[]const u8 = if (id) |i| sf.find(values, i) else null;
    const folder = sf.startFolder(self.shell_family, found) orelse return;

    switch (self.shell_family) {
        .windows => {
            if (!wd_untouched) return;
            if (!apprt.ipc.shell_family.isWindowsPath(folder)) {
                log.warn("shell-working-directory {s}: not a Windows folder, ignored", .{folder});
                return;
            }
            config.@"working-directory" = .{ .path = try carena.dupe(u8, folder) };
        },
        .wsl => {
            const applied = try self.applyWslFolder(config, folder);
            log.info("wsl start folder: {s} applied={}", .{ folder, applied });
        },
    }
}

/// Start this WSL pane in the Linux `folder` (T3770's per-shell folder, or
/// T3772's inherited one): the shell's default `--cd ~` becomes `--cd
/// <folder>`, and an interactive `wsl.exe` that names no folder gets one
/// (`shell_folder.withWslStartFolder`). Rewrites whichever argv this pane will
/// actually run - the IPC-built `remote_command_argv`, else the configured
/// `command`, kept in its own form (a `.shell` line is what the agent path
/// execs as its words, T3750). False when nothing changed: the argv already
/// names another folder, runs a command, or is a line a spaced folder cannot
/// ride.
fn applyWslFolder(self: *Surface, config: *configpkg.Config, folder: []const u8) !bool {
    const sf = apprt.ipc.shell_folder;
    const carena = config._arena.?.allocator();
    if (self.remote_command_argv) |a| {
        const next = (try sf.withWslStartFolder(carena, a, folder)) orelse return false;
        const plain = try carena.alloc([]const u8, next.len);
        for (next, 0..) |n, i| plain[i] = n;
        self.remote_command_argv = plain;
        return true;
    }
    const command = config.command orelse return false;
    const a: []const []const u8 = switch (command) {
        .direct => |d| argv: {
            const out = try carena.alloc([]const u8, d.len);
            for (d, 0..) |w, i| out[i] = w;
            break :argv out;
        },
        .shell => |s| try sf.splitCommandLine(carena, s),
    };
    const next = (try sf.withWslStartFolder(carena, a, folder)) orelse return false;
    config.command = switch (command) {
        .direct => .{ .direct = next },
        .shell => .{ .shell = (try sf.joinCommandLine(carena, next)) orelse {
            log.warn("wsl folder {s}: a folder with spaces cannot ride a shell command line, ignored", .{folder});
            return false;
        } },
    };
    return true;
}

/// The folder a new `child`-family pane opened from this one inherits
/// (T3754): this pane's live or reported folder, kept only when both panes are
/// the same family (`shell_family.inherit`). A WSL child gets this WSL pane's
/// OSC 7 report as a Linux path; a Windows child of a WSL pane gets null - its
/// own starting folder - rather than a Linux path or the Windows folder
/// `wsl.exe` was started in. Owned by `alloc` (an arena in every caller).
pub fn inheritFolder(
    self: *Surface,
    alloc: Allocator,
    child: apprt.ipc.shell_family.Family,
    folder: ?[]const u8,
) ?[]const u8 {
    return apprt.ipc.shell_family.inherit(alloc, self.shell_family, child, folder) catch null;
}

/// This pane's reported folder (its OSC 7), or null when it has reported none.
/// For a WSL pane that is the Linux folder its prompt is in (T3754); the
/// process read `livePwd` makes is the Windows folder `wsl.exe` started in,
/// which is never the answer for one.
pub fn reportedPwd(self: *Surface, alloc: Allocator) ?[]const u8 {
    if (!self.pwd_reported) return null;
    return self.core_surface.pwd(alloc) catch null;
}

/// The family a plain new tab/split/window opens: the configured default
/// shell's (T3754).
pub fn defaultFamily(app: *App) apprt.ipc.shell_family.Family {
    return launchFamily(null, null, app.config.command);
}

/// Fold the shell's REAL working directory into the cache (T758).
///
/// A no-op for a shell that reports OSC 7 — `livePwd` stands down for those,
/// because their reports are already live — and for a directory that has not
/// moved. It exists for the other family: `cmd.exe` reports nothing, so the
/// cache would sit frozen at the pane's starting directory and a banner's
/// `.\…` link would keep pointing there long after the prompt moved on. Two
/// bounded process reads, taken at the moment a link is about to be acted
/// on rather than on a timer.
pub fn syncPwdFromOs(self: *Surface) void {
    const alloc = self.app.core_app.alloc;
    const live = self.livePwd(alloc) orelse return;
    defer alloc.free(live);
    self.setPwd(live);
}

/// True when this pane's shell is sitting idle — nothing is running under it,
/// so closing the pane destroys no work (T41). `map` is a Toolhelp32 snapshot
/// (`ProcessTree.snapshot`); callers closing a whole window take one for every
/// pane rather than one each.
///
/// A CROSS-MACHINE pane has no local pid to walk, so it asks the machine that
/// owns the process instead: the agent samples its own process table and pushes
/// the answer (`META{has_descendants}`, T356), and this reads the last pushed
/// value. That path is only reached when there is no local pid — where we have
/// one, the snapshot taken at close time is the exact answer and wins.
///
/// Answers FALSE whenever it cannot know: a surface that is not up yet, a shell
/// missing from the snapshot (Toolhelp32 failed, and an empty map would
/// otherwise read as "nothing is running"), a remote pane whose agent never
/// reported (too old, not sampled yet) or whose link is down, a read-only
/// surface, or `confirm-close-surface = always` — a confirmation the user
/// configured unconditionally is not a question about the shell.
pub fn shellIsIdle(self: *Surface, map: *const ProcessTree.PidMap) bool {
    if (!self.core_surface_ready) return false;
    if (self.core_surface.readonly) return false;
    if (self.core_surface.config.confirm_close_surface == .always) return false;
    const pid = self.shellPid();
    if (pid != 0) {
        if (!ProcessTree.contains(map, pid)) return false;
        return !ProcessTree.hasDescendants(map, pid);
    }
    return switch (self.core_surface.io.backend) {
        .exec => false,
        .remote => |*r| !(r.shellHasDescendants() orelse return false),
    };
}

/// True when this pane's shell is visibly RUNNING a command - it has a live
/// descendant (T1403). The core asks this before acting on its prompt marks
/// (`Surface.frontendSeesCommandRunning`): clear-screen would otherwise send a
/// form-feed into the running program, and cursor-click-to-move would send it
/// arrow keys, because ConPTY's marks read "at the prompt" all through a
/// cmd.exe command.
///
/// Unlike `shellIsIdle` this is not a close question, so the confirm setting
/// and read-only play no part, and "cannot tell" answers FALSE - the marks
/// then decide exactly as they did before. Only a command positively seen
/// running overrules them.
pub fn commandRunning(self: *Surface) bool {
    if (!self.core_surface_ready) return false;
    const pid = self.shellPid();
    if (pid != 0) {
        const alloc = self.app.core_app.alloc;
        var map = ProcessTree.snapshot(alloc) catch return false;
        defer map.deinit(alloc);
        return ProcessTree.contains(&map, pid) and
            ProcessTree.hasDescendants(&map, pid);
    }
    return switch (self.core_surface.io.backend) {
        .exec => false,
        .remote => |*r| r.shellHasDescendants() orelse false,
    };
}

/// Whether a Ctrl+V over an image-with-its-address clipboard should go to
/// Claude Code instead of pasting the address (T2721; the rule and why it
/// is this narrow are in `claude_image_paste.zig`). Asked only for that rare
/// clipboard shape, so the process snapshot and the keybindings read never
/// run on an ordinary paste. Anything it cannot establish answers false,
/// which pastes the text exactly as before.
fn pasteImageToClaude(self: *Surface) bool {
    const alloc = self.app.core_app.alloc;
    const claude_running = ProcessTree.claudeRunsUnder(alloc, self.shellPid());
    const bound = bound: {
        if (!claude_running) break :bound false;
        const home_path = std.process.getEnvVarOwned(alloc, "USERPROFILE") catch break :bound false;
        defer alloc.free(home_path);
        var home = std.fs.openDirAbsolute(home_path, .{}) catch break :bound false;
        defer home.close();
        const kb: ClaudeKeybinding = .{ .home = home };
        break :bound kb.imagePasteBound(alloc);
    };
    if (claude_running and !bound) {
        log.info("paste: Claude Code pane, but Chat ctrl+v is not chat:imagePaste; pasting the text (T2721)", .{});
    }
    return claude_image_paste.passToClaude(.{
        .user_paste = true,
        .image = true,
        .companion_text = true,
        .claude_running = claude_running,
        .image_paste_bound = bound,
    });
}

/// `shellIsIdle` against a snapshot taken here. A failed snapshot answers
/// "not idle", same as an unknown shell.
pub fn shellIsIdleNow(self: *Surface) bool {
    const alloc = self.app.core_app.alloc;
    var map = ProcessTree.snapshot(alloc) catch return false;
    defer map.deinit(alloc);
    return self.shellIsIdle(&map);
}

/// Whether closing this surface has to CONFIRM first (T1398).
///
/// `process_active` is the core's own verdict (`Surface.needsConfirmQuit`),
/// and on Windows it cannot be trusted in the affirmative direction. It
/// resolves the ordinary `confirm-close-surface = true` case through
/// `cursorIsAtPrompt`, which reads OSC 133 semantic prompt marks — and on
/// Windows those marks arrive from ConPTY rather than from the shell, so
/// cmd.exe gets a `133;B` (input starts) at its prompt and no `133;C` when a
/// command starts. The cursor therefore still reads "at the prompt" while a
/// build is running, the core answers "nothing active", and the confirmation
/// that stands between Ctrl+Shift+W and that build never appears — the pane
/// just closes. The IDLE half looked right, which is why this survived T41.
///
/// So the process table decides the one case it can see, exactly as T41
/// established for the opposite direction, and the core's verdict decides only
/// what the process table cannot know: an explicit `= false`, and a child that
/// has already exited. `shellIsIdle` itself already answers FALSE for the
/// forced branches (`= always`, read-only), so those are re-stated here rather
/// than relied upon.
pub fn closeNeedsConfirm(
    self: *Surface,
    map: *const ProcessTree.PidMap,
    process_active: bool,
) bool {
    // Nothing to ask about a surface that never came up; the core's verdict is
    // all there is.
    if (!self.core_surface_ready) return process_active;
    if (self.core_surface.readonly) return true;
    if (self.core_surface.child_exited) return false;
    return switch (self.core_surface.config.confirm_close_surface) {
        .false => false,
        .always => true,
        // A default shell the user has sent nothing to is running nothing
        // they started (T3133, the core's `fresh_default_shell`): close it
        // without asking even when its startup has a child running (a
        // profile's helper) or its pid is not known yet - both of which the
        // process table reads as "busy". The core's own verdict says the same,
        // but it is not consulted for `.true` here, so the rule is re-stated.
        .true => if (self.core_surface.fresh_default_shell and
            !self.core_surface.user_input_sent)
            false
        else
            !self.shellIsIdle(map),
    };
}

/// `closeNeedsConfirm` against a snapshot taken here. A failed snapshot
/// answers "not idle", so it confirms.
pub fn closeNeedsConfirmNow(self: *Surface, process_active: bool) bool {
    const alloc = self.app.core_app.alloc;
    var map = ProcessTree.snapshot(alloc) catch ProcessTree.PidMap.empty;
    defer map.deinit(alloc);
    return self.closeNeedsConfirm(&map, process_active);
}

pub fn close(self: *Surface, process_active: bool) void {
    log.debug("Surface.close called process_active={}", .{process_active});
    // If a shell command is still running, prompt the user before
    // closing. Without this, Ctrl+Shift+W silently kills the running
    // process — macOS shows the same kind of dialog for parity.
    //
    // `process_active` is the core's verdict, and on Windows it answers the
    // wrong question in BOTH directions: it comes from `cursorIsAtPrompt`, and
    // the OSC 133 marks that feeds on arrive here from ConPTY rather than from
    // the shell. An idle shell sitting at its prompt looked identical to a
    // running build (T41), and a running build can look like an idle prompt
    // (T1398). The process table is what knows here, so `closeNeedsConfirm`
    // asks it and keeps the core's verdict only for what it alone can say.
    //
    // A CROSS-MACHINE pane can offer DISCONNECT instead (T1390): close the pane
    // here and leave its agent session - and the process inside it - running on
    // the box that hosts it. That widens the gate past the idle check, because
    // an idle shell on another machine is exactly the one worth walking away
    // from. It is widened HERE, at an interactive caller; `+close` and the
    // other scripted paths never reach this function, so nothing programmatic
    // can raise a modal.
    const offering = session_disconnect.machineIsDisconnectable(
        self.parent_window.remote_machine != null,
    ) and session_disconnect.isDisconnectable(self.disconnectFacts());

    if (offering) {
        var text_buf: [session_disconnect.text_cap]u8 = undefined;
        const text = session_disconnect.informativeText(
            &text_buf,
            if (self.parent_window.remote_machine) |m| m.displayName() else null,
            1,
        );
        var wide: [session_disconnect.text_cap * 2:0]u16 = undefined;
        const wlen = std.unicode.utf8ToUtf16Le(&wide, text) catch 0;
        wide[wlen] = 0;

        const result = ConfirmDialog.show(
            self.app,
            self.parent_window.hwnd,
            self.parent_window.scale,
            self.hwnd,
            .{
                .title = std.unicode.utf8ToUtf16LeStringLiteral("Ghoztty"),
                .text = wide[0..wlen :0],
                .ok_label = std.unicode.utf8ToUtf16LeStringLiteral("Close"),
                .alt_label = std.unicode.utf8ToUtf16LeStringLiteral("Disconnect"),
                // Disconnect is the default: the answer that ends nothing.
                .default_alt = true,
            },
        );
        switch (result) {
            .cancel => return,
            .ok => {},
            .alt => self.pinDetach(),
        }
    } else if (self.closeNeedsConfirmNow(process_active)) {
        const result = ConfirmDialog.show(
            self.app,
            self.parent_window.hwnd,
            self.parent_window.scale,
            self.hwnd,
            .{
                .title = std.unicode.utf8ToUtf16LeStringLiteral("Ghoztty"),
                .text = std.unicode.utf8ToUtf16LeStringLiteral(
                    "A process is still running in this terminal.\nClose anyway?",
                ),
            },
        );
        if (result != .ok) return;
    }
    // Defer destruction to the message loop via PostMessage.
    // This avoids calling surface.deinit() from inside core_surface
    // callbacks (during tick), which causes reentrancy and crashes.
    // The WM_CLOSE handler in surfaceWndProc will call closeTab.
    if (self.hwnd) |hwnd| {
        _ = w32.PostMessageW(hwnd, w32.WM_CLOSE, 0, 0);
    }
}

/// Mark whether this surface's agent session should CLOSE (terminate the
/// child + free the session) rather than DETACH (keep-alive for re-attach)
/// when the surface is eventually freed (T89e). Set true on user-initiated
/// pane/tab/window close paths BEFORE the surface is deinitialized; never on
/// app-quit teardown (Window.deinit), so quitting leaves sessions alive for
/// the next launch. No-op for local exec surfaces (the child dies with the
/// surface anyway) and before core-surface init.
/// A CLOSE marking is REFUSED while the pane is Disconnect-pinned (T1390), and
/// silently: the callers are the ordinary close paths, all of which mark
/// unconditionally, and none of them has anything useful to do about a refusal.
/// A DETACH marking always goes through — it agrees with the pin.
pub fn setSessionCloseIntent(self: *Surface, intent: bool) void {
    const resolved = self.detach_pin.resolve(intent) orelse return;
    if (self.core_surface_ready) self.core_surface.setSessionCloseIntent(resolved);
}

/// Record the user's **Disconnect** for this pane (T1390).
pub fn pinDetach(self: *Surface) void {
    self.detach_pin.pin();
}

/// Release the pin: this pane is live again (re-adopted by a `+rearrange` that
/// kept it), so a LATER close is a close like any other.
pub fn clearDetachPin(self: *Surface) void {
    self.detach_pin.clear();
}

/// The facts `session_disconnect` decides on, read off this live pane.
pub fn disconnectFacts(self: *Surface) session_disconnect.PaneFacts {
    return .{
        .has_surface = true,
        .process_exited = !self.core_surface_ready or self.core_surface.child_exited,
        .confirm_close_enabled = self.core_surface_ready and
            self.core_surface.config.confirm_close_surface != .false,
    };
}

pub fn supportsClipboard(
    self: *const Surface,
    clipboard_type: apprt.Clipboard,
) bool {
    _ = self;
    return switch (clipboard_type) {
        .standard => true,
        .selection, .primary => false,
    };
}

/// Show a modal clipboard confirmation dialog on the owning window and
/// return true if the user approved. Mirrors the macOS/GTK clipboard
/// confirmation flow so the core's paste-protection and OSC 52
/// authorization guards actually gate the operation on Windows.
fn confirmClipboard(
    self: *Surface,
    comptime message: [:0]const u8,
    comptime title: [:0]const u8,
) bool {
    // default_cancel: an accidental Enter must not approve.
    const result = ConfirmDialog.show(
        self.app,
        self.parent_window.hwnd,
        self.parent_window.scale,
        self.hwnd,
        .{
            .title = std.unicode.utf8ToUtf16LeStringLiteral(title),
            .text = std.unicode.utf8ToUtf16LeStringLiteral(message),
        },
    );
    return result == .ok;
}

pub fn clipboardRequest(
    self: *Surface,
    clipboard_type: apprt.Clipboard,
    state: apprt.ClipboardRequest,
) !bool {
    // Only the standard clipboard is supported on Win32.
    if (clipboard_type != .standard) return false;

    const alloc = self.app.core_app.alloc;

    // A picture beside nothing but its own web address (a browser's "Copy
    // image") - see `pasteImageToClaude` below. Decided while the clipboard
    // is open, acted on after it is closed.
    var image_with_companion = false;

    // Read the clipboard into an owned UTF-8 string in a tight scope so the
    // system clipboard is CLOSED before any modal confirmation dialog — the
    // dialog can be up for an unbounded time and would otherwise block every
    // other process's clipboard access.
    const utf8z: [:0]const u8 = blk: {
        // Retried: another process holding the clipboard for a few
        // milliseconds is normal, and a refused open here means the paste
        // silently does nothing (T947).
        if (!clipboard_open.open(self.hwnd)) {
            log.warn("OpenClipboard failed", .{});
            return false;
        }
        defer _ = w32.CloseClipboard();

        const hglobal = w32.GetClipboardData(w32.CF_UNICODETEXT) orelse {
            // No text. A clipboard holding files - Explorer's ctrl+C, an
            // image pane's ctrl+C beside its picture (T1909) - pastes their
            // paths, as Mac pastes a copied file URL (T3581). Anything else
            // returns false, which hands ^V to the program (T154).
            const hdrop_mem = w32.GetClipboardData(w32.CF_HDROP) orelse return false;
            const files = hdropText(alloc, @ptrCast(hdrop_mem)) orelse return false;
            defer alloc.free(files);
            if (!path_paste.pasteFiles(false, files.len)) return false;
            // A picture beside the file is the image pane's copy: in a
            // Claude Code pane bound for image paste, the picture still goes
            // to Claude, exactly as before the paths were readable (T2721).
            image_with_companion = state == .paste and clipboard_image.available();
            log.info("paste: no text on the clipboard, pasting {d} byte(s) of file path(s) (T3581)", .{files.len});
            break :blk try alloc.dupeZ(u8, files);
        };
        const ptr16 = w32.GlobalLock(hglobal) orelse {
            log.warn("GlobalLock failed", .{});
            return false;
        };
        defer _ = w32.GlobalUnlock(hglobal);

        const wptr: [*]const u16 = @ptrCast(@alignCast(ptr16));
        var wlen: usize = 0;
        while (wptr[wlen] != 0) wlen += 1;

        const utf8 = std.unicode.utf16LeToUtf8Alloc(alloc, wptr[0..wlen]) catch |err| {
            log.warn("utf16LeToUtf8Alloc failed: {}", .{err});
            return false;
        };
        defer alloc.free(utf8);
        image_with_companion = state == .paste and clipboard_image.available() and
            claude_image_paste.textIsImageCompanion(utf8);
        break :blk try alloc.dupeZ(u8, utf8);
    };
    defer alloc.free(utf8z);

    // Returning false is what hands ^V to the program (T154).
    if (image_with_companion and self.pasteImageToClaude()) {
        log.info("paste: image + its address on the clipboard in a Claude Code pane; ^V goes to Claude (T2721)", .{});
        return false;
    }

    // The confirmation prompt below runs a modal message loop that can tick
    // the core (child-exited → surface close → this Surface freed). Capture
    // what we need to re-resolve the surface by id afterwards rather than
    // dereferencing `self`.
    const core_app = self.app.core_app;
    const surface_id = self.core_surface.id;

    // Complete with confirmed=false so the core runs its safety checks. If it
    // flags the paste as unsafe (paste-protection) or the OSC 52 read as
    // unauthorized (clipboard-read = ask), prompt and only re-complete with
    // confirmed=true on approval. Passing confirmed=true up front — as this
    // used to — silently disabled both guards on Windows.
    self.core_surface.completeClipboardRequest(state, utf8z, false) catch |err| {
        // confirmClipboard takes comptime strings (utf8ToUtf16LeStringLiteral),
        // so each error path calls it with its own literals. `self` may be
        // freed while the modal dialog pumps messages, so re-resolve the
        // surface by id before re-completing.
        const approved = switch (err) {
            error.UnsafePaste => self.confirmClipboard(
                "The text being pasted contains characters that could run " ++
                    "commands unexpectedly (for example, newlines).\n\nPaste anyway?",
                "Ghoztty \u{2014} Potentially Unsafe Paste",
            ),
            error.UnauthorizedPaste => self.confirmClipboard(
                "An application is requesting access to read the clipboard.\n\nAllow this?",
                "Ghoztty \u{2014} Authorize Clipboard Access",
            ),
            else => {
                log.err("completeClipboardRequest error: {}", .{err});
                return true;
            },
        };
        if (approved) {
            const cs = core_app.findSurfaceByID(surface_id) orelse return true;
            cs.completeClipboardRequest(state, utf8z, true) catch |e| {
                log.err("completeClipboardRequest (confirmed) error: {}", .{e});
            };
        }
    };

    return true;
}

pub fn setClipboard(
    self: *Surface,
    clipboard_type: apprt.Clipboard,
    contents: []const apprt.ClipboardContent,
    confirm: bool,
) !void {
    // Only the standard clipboard is supported on Win32.
    if (clipboard_type != .standard) return;

    // The confirm dialog below pumps messages and can free `self` (child
    // exit → surface close). Capture the App (stable for the process) and
    // avoid dereferencing `self` after the prompt.
    const app = self.app;

    // When the core requests confirmation (e.g. an OSC 52 clipboard write
    // with clipboard-write = ask), prompt before writing. Previously the
    // flag was discarded, so remote apps could write the clipboard silently.
    if (confirm) {
        if (!self.confirmClipboard(
            "An application is requesting to write to the system clipboard.\n\nAllow this?",
            "Ghoztty \u{2014} Authorize Clipboard Access",
        )) return;
    }

    // Find the text/plain content.
    const text = blk: {
        for (contents) |c| {
            if (std.mem.eql(u8, c.mime, "text/plain")) break :blk c.data;
        }
        // No text/plain content; nothing to write.
        return;
    };

    const alloc = app.core_app.alloc;

    // Convert UTF-8 to UTF-16LE.  Add 1 for the null terminator.
    const utf16 = try std.unicode.utf8ToUtf16LeAlloc(alloc, text);
    defer alloc.free(utf16);

    // Size in bytes including the null terminator (u16 → 2 bytes each).
    const byte_size = (utf16.len + 1) * @sizeOf(u16);

    // Allocate a moveable global memory block.
    const hglobal = w32.GlobalAlloc(w32.GMEM_MOVEABLE, byte_size) orelse {
        log.warn("GlobalAlloc failed for clipboard write", .{});
        return;
    };

    const dst_bytes = w32.GlobalLock(hglobal) orelse {
        log.warn("GlobalLock failed for clipboard write", .{});
        _ = w32.GlobalFree(hglobal);
        return;
    };

    // Copy the UTF-16LE data (including null terminator) into the block.
    const dst16: [*]u16 = @ptrCast(@alignCast(dst_bytes));
    @memcpy(dst16[0..utf16.len], utf16);
    dst16[utf16.len] = 0; // null terminator

    _ = w32.GlobalUnlock(hglobal);

    // No explicit owner: this write is not tied to the (possibly freed) surface
    // hwnd, so it claims the APP's clipboard window instead of no window at all
    // (T992) — the empty-then-set pair below is only atomic while a real window
    // owns the open, and another app slipping between the two is how a copy
    // silently ends up holding that app's content.
    // Retried for the same reason as the paste read above (T947): a copy that
    // loses the race is a keystroke that vanished with no message.
    if (!clipboard_open.open(null)) {
        log.warn("OpenClipboard failed for clipboard write", .{});
        _ = w32.GlobalFree(hglobal);
        return;
    }
    defer _ = w32.CloseClipboard();

    _ = w32.EmptyClipboard();

    // SetClipboardData takes ownership of hglobal on success.
    if (w32.SetClipboardData(w32.CF_UNICODETEXT, hglobal) == null) {
        log.warn("SetClipboardData failed", .{});
        _ = w32.GlobalFree(hglobal);
    }
}

pub fn defaultTermioEnv(self: *const Surface) !std.process.EnvMap {
    const alloc = self.app.core_app.alloc;
    var env = try internal_os.getEnvMap(alloc);
    errdefer env.deinit();

    // T1972: the same user-environment merge the agent applies to every shell
    // it spawns (T42). This is the exec path: persistence off, or the restore
    // fallback when the local agent cannot be reached inside its bound (an
    // installer just killed it, it is still coming up). The app's own
    // environment is a snapshot of whoever launched it, and an app relaunched
    // by msiexec / Restart Manager carries a PATH without the user's entries,
    // so those restored panes found no user tools while a pane opened a minute
    // later, through the agent, did. Additive, so it never weakens what the
    // app already has.
    internal_os.user_env.overlay(alloc, &env);

    // TERM and COLORTERM are set by termio/Exec.zig with platform-aware
    // logic (checking for terminfo, resources_dir, etc.). Do not set them here.

    return env;
}

/// Set the pane title. Called from performAction(.set_title) — the
/// terminal-reported (OSC 0/2) path. While the user holds a manual pane
/// title (setUserTitle), terminal titles are remembered for
/// restore-on-clear but do not displace it (T92).
pub fn setTitle(self: *Surface, title: [:0]const u8) void {
    const alloc = self.app.core_app.alloc;
    const copy = alloc.dupeZ(u8, title) catch return;
    if (self.title_from_terminal) |old| {
        alloc.free(old);
        self.title_from_terminal = copy;
        return;
    }
    if (self.title) |old| alloc.free(old);
    self.title = copy;
    if (self.pane_view) |pv| self.parent_window.onPaneTitleChanged(pv, title);
}

/// Cache the pane's working directory (core `.pwd` action, or the one-time
/// seed from the terminal on the first `+list`). GUI thread only.
pub fn setPwd(self: *Surface, pwd_str: []const u8) void {
    const alloc = self.app.core_app.alloc;
    // Shell integration reports the cwd on EVERY prompt, so "did it move?"
    // is the question, not "was it reported?" (T758).
    const moved = self.pwd == null or !std.mem.eql(u8, self.pwd.?, pwd_str);
    const copy = alloc.dupeZ(u8, pwd_str) catch return;
    if (self.pwd) |old| alloc.free(old);
    self.pwd = copy;

    // A banner carrying `.\…`/`..\…` links means something different in the
    // new directory, so re-resolve it against the cwd it is read in — Mac's
    // banner parser takes the cwd on every render pass (T758).
    if (moved) {
        if (self.banner_overlay) |b| {
            if (self.banner_text) |t| _ = b.refreshForCwd(t);
        }
    }
}

/// Set (or clear, with null) the user's manual pane title ("Change Pane
/// Title…" prompt, T92). While set, terminal-reported titles are
/// remembered but don't displace it; clearing restores the last
/// terminal-reported title.
pub fn setUserTitle(self: *Surface, title: ?[]const u8) void {
    const alloc = self.app.core_app.alloc;
    if (title) |t| {
        const copy = alloc.dupeZ(u8, t) catch return;
        if (self.title_from_terminal == null) {
            // First manual set: the current (terminal) title becomes the
            // remembered restore value. Ownership moves; no copy.
            self.title_from_terminal = self.title orelse
                (alloc.dupeZ(u8, "") catch null);
            self.title = null;
        }
        if (self.title) |old| alloc.free(old);
        self.title = copy;
    } else {
        // No manual title active: nothing to clear.
        const remembered = self.title_from_terminal orelse return;
        self.title_from_terminal = null;
        if (self.title) |old| alloc.free(old);
        self.title = remembered;
    }
    // T3176: a user title is persisted pinned (`Leaf.title_set_by_user`);
    // save at once rather than waiting on an unrelated layout write.
    self.app.markLayoutDirty();
    if (self.title) |t| {
        if (self.pane_view) |pv| self.parent_window.onPaneTitleChanged(pv, t);
    }
}

/// Toggle fullscreen mode. Delegates to the parent Window.
pub fn toggleFullscreen(self: *Surface) void {
    self.parent_window.toggleFullscreen();
}

/// Set the mouse cursor shape. Caches the handle so WM_SETCURSOR can
/// restore it (Windows resets the cursor on every mouse move otherwise).
pub fn setMouseShape(self: *Surface, shape: terminal.MouseShape) void {
    const cursor = switch (shape) {
        .text => w32.LoadCursorW(null, w32.IDC_IBEAM),
        .pointer => w32.LoadCursorW(null, w32.IDC_HAND),
        .crosshair => w32.LoadCursorW(null, w32.IDC_CROSS),
        .e_resize, .w_resize, .ew_resize => w32.LoadCursorW(null, w32.IDC_SIZEWE),
        .n_resize, .s_resize, .ns_resize => w32.LoadCursorW(null, w32.IDC_SIZENS),
        .nwse_resize, .nw_resize, .se_resize => w32.LoadCursorW(null, w32.IDC_SIZENWSE),
        .nesw_resize, .ne_resize, .sw_resize => w32.LoadCursorW(null, w32.IDC_SIZENESW),
        .not_allowed => w32.LoadCursorW(null, w32.IDC_NO),
        .progress => w32.LoadCursorW(null, w32.IDC_APPSTARTING),
        .wait => w32.LoadCursorW(null, w32.IDC_WAIT),
        else => w32.LoadCursorW(null, w32.IDC_ARROW),
    };
    self.current_cursor = cursor;
    if (cursor) |c| _ = w32.SetCursor(c);
}

/// Handle WM_SETCURSOR — restore our cached cursor so Windows doesn't
/// reset it to the class cursor (IDC_ARROW) on every mouse move.
/// Returns true if we handled it (caller should return TRUE).
pub fn handleSetCursor(self: *Surface) bool {
    // Hidden cursor: pass NULL.
    if (!self.mouse_visible) {
        _ = w32.SetCursor(null);
        return true;
    }
    if (self.current_cursor) |c| {
        _ = w32.SetCursor(c);
        return true;
    }
    return false;
}

/// Child window ID for the search edit control.
pub const SEARCH_EDIT_ID: u16 = 100;

/// Show or hide the search bar.
/// Show (or clear, when url is empty) the hovered-URL preview at the
/// bottom-left of the surface, like a browser status bubble. Driven by the
/// mouse_over_link action.
pub fn setMouseOverLink(self: *Surface, url: []const u8) void {
    if (url.len == 0) {
        if (self.link_preview_hwnd) |h| _ = w32.ShowWindow(h, w32.SW_HIDE);
        return;
    }
    const hwnd = self.hwnd orelse return;
    const s = self.scale;

    if (self.link_preview_hwnd == null) {
        self.link_preview_hwnd = w32.CreateWindowExW(
            w32.WS_EX_TOOLWINDOW | w32.WS_EX_NOACTIVATE,
            std.unicode.utf8ToUtf16LeStringLiteral("STATIC"),
            std.unicode.utf8ToUtf16LeStringLiteral(""),
            w32.WS_POPUP | w32.WS_BORDER | w32.SS_CENTERIMAGE,
            0,
            0,
            10,
            10,
            self.parent_window.hwnd orelse return,
            null,
            self.app.hinstance,
            null,
        );
    }
    const preview = self.link_preview_hwnd orelse return;
    // Made here rather than with the window, so a DPI change (which drops
    // it) gets a font at the new scale on the next hover (T2885).
    if (self.link_font == null) {
        self.link_font = rampFont(type_ramp.body(s));
        if (self.link_font) |f| _ = w32.SendMessageW(preview, w32.WM_SETFONT, @intFromPtr(f), 1);
    }

    var buf16: [512]u16 = undefined;
    const truncated = if (url.len > 480) url[0..480] else url;
    const len16 = std.unicode.utf8ToUtf16Le(&buf16, truncated) catch return;
    buf16[@min(len16, buf16.len - 1)] = 0;
    _ = w32.SetWindowTextW(preview, @ptrCast(&buf16));

    // The text's measured width in its own font (T2885: the ramp's body is a
    // pixel bigger than the 13 it replaced, and a per-character guess would
    // clip a long URL), falling back to that guess if the DC is unavailable.
    // Capped to the surface width.
    const pad: i32 = @intFromFloat(@round(12.0 * s));
    const text_w: i32 = measured: {
        const n: i32 = @intCast(len16);
        const guess = n * @as(i32, @intFromFloat(@round(7.0 * s)));
        const font = self.link_font orelse break :measured guess;
        const dc = w32.GetDC(preview) orelse break :measured guess;
        defer _ = w32.ReleaseDC(preview, dc);
        const old = w32.SelectObject(dc, font);
        defer _ = w32.SelectObject(dc, old);
        var size: w32.SIZE = undefined;
        if (w32.GetTextExtentPoint32W(dc, &buf16, n, &size) == 0) break :measured guess;
        break :measured size.cx;
    };
    const pw: i32 = @min(@as(i32, @intCast(self.width)), text_w + pad);
    const ph: i32 = @intFromFloat(@round(22.0 * s));
    // The bottom of the grid, which `self.height` measures from below the
    // banner band a spanning window carries (T2567).
    var pt = w32.POINT{ .x = 0, .y = banner_layout.clientY(@as(i32, @intCast(self.height)) - ph, self.gridBand()) };
    _ = w32.ClientToScreen(hwnd, &pt);
    _ = w32.SetWindowPos(preview, null, pt.x, pt.y, pw, ph, w32.SWP_NOACTIVATE | w32.SWP_NOZORDER);
    _ = w32.ShowWindow(preview, w32.SW_SHOWNOACTIVATE);
    // AFTER the show, because the show is half the reason to heal (T180):
    // `SW_SHOWNOACTIVATE` lifts a popup to the top of the non-topmost band,
    // and a link hovered in a BACKGROUND window then parks its bubble over
    // whatever application is actually in front. The other half is the stray
    // `WS_EX_TOPMOST` T142 was filed for, which on this popup would survive
    // every later hover — see `overlay_zorder.zig` for both.
    w32.healOverlayZOrder(preview, hwnd);
}

/// Store the total match count from the search_total action and refresh
/// the "selected/total" label in the search bar.
pub fn setSearchTotal(self: *Surface, total: ?usize) void {
    self.search_total = total;
    self.updateSearchCountLabel();
}

/// Store the selected match index (0-based) from the search_selected
/// action and refresh the "selected/total" label in the search bar.
pub fn setSearchSelected(self: *Surface, selected: ?usize) void {
    self.search_selected = selected;
    self.updateSearchCountLabel();
}

fn updateSearchCountLabel(self: *Surface) void {
    const label = self.search_count_label orelse return;
    var buf8: [32]u8 = undefined;
    const text8: []const u8 = blk: {
        const total = self.search_total orelse break :blk "";
        if (total == 0) break :blk "0/0";
        if (self.search_selected) |sel| {
            break :blk std.fmt.bufPrint(&buf8, "{d}/{d}", .{ sel + 1, total }) catch "";
        }
        break :blk std.fmt.bufPrint(&buf8, "-/{d}", .{total}) catch "";
    };
    var buf16: [64]u16 = undefined;
    const len16 = std.unicode.utf8ToUtf16Le(&buf16, text8) catch 0;
    buf16[len16] = 0;
    _ = w32.SetWindowTextW(label, @ptrCast(&buf16));
}

pub fn setSearchActive(self: *Surface, active: bool, needle: [:0]const u8) void {
    if (active) {
        // Close command palette if open (mutual exclusion)
        if (self.palette_active) {
            self.setCommandPaletteActive(false);
        }
        self.search_active = true;
        self.ensureSearchBar();
        if (self.search_hwnd) |popup| {
            self.positionSearchBar();
            _ = w32.ShowWindow(popup, w32.SW_SHOW);

            // Set the search text if provided
            if (needle.len > 0) {
                if (self.search_edit) |edit| {
                    var wbuf: [512]u16 = undefined;
                    const wlen = std.unicode.utf8ToUtf16Le(&wbuf, needle) catch 0;
                    if (wlen < wbuf.len) {
                        wbuf[wlen] = 0;
                        _ = w32.SetWindowTextW(edit, @ptrCast(&wbuf));
                    }
                }
            }

            // Focus the edit control
            if (self.search_edit) |edit| {
                _ = w32.SetFocus(edit);
            }
        }
    } else {
        self.search_active = false;
        self.search_total = null;
        self.search_selected = null;
        self.updateSearchCountLabel();
        if (self.search_hwnd) |popup| {
            _ = w32.ShowWindow(popup, 0); // SW_HIDE
        }
        // Return focus to the main window (deferred — T48).
        if (self.hwnd) |hwnd| {
            App.deferSetFocus(hwnd);
        }
    }
}

/// Create the search popup window if it doesn't exist. The popup is a
/// small top-level window (WS_POPUP) that floats over the main window.
/// A child Edit control inside it handles the actual text input.
/// We can't use a child window of the main HWND because OpenGL covers
/// the entire client area and paints over child controls.
///
/// NOT an overlay, and deliberately not healed (T721). This popup is
/// ACTIVATABLE — no `WS_EX_NOACTIVATE`, `SW_SHOW` activates it, focus goes
/// into its EDIT — and it dismisses itself on `EN_KILLFOCUS` of that edit
/// (`App.zig`), so it can never be visible while its window is in the
/// background. That is the only way a popup reaches the T142 defect, so
/// `healOverlayZOrder` here would be dead code. The full verdict for every
/// `WS_POPUP` in this frontend is in `overlay_zorder.zig`'s module doc;
/// section I of `test\win32\overlay-zorder.ps1` is the measurement.
fn ensureSearchBar(self: *Surface) void {
    if (self.search_hwnd != null) return;

    const s = self.scale;
    const bar_w: i32 = @intFromFloat(@round(310.0 * s));
    const bar_h: i32 = @intFromFloat(@round(32.0 * s));
    const pad: i32 = @intFromFloat(@round(4.0 * s));

    // Create the popup container (no title bar, tool window so it
    // doesn't appear in the taskbar). Parent is the top-level Window
    // HWND so it floats above the terminal surface.
    const popup = w32.CreateWindowExW(
        w32.WS_EX_TOOLWINDOW,
        App.SEARCH_BAR_CLASS_NAME,
        std.unicode.utf8ToUtf16LeStringLiteral(""),
        w32.WS_POPUP | w32.WS_BORDER,
        0,
        0,
        bar_w,
        bar_h,
        self.parent_window.hwnd orelse return,
        null,
        self.app.hinstance,
        null,
    ) orelse return;

    // The popup's frame follows the same surface its body paints from
    // (T563) - it was pinned dark, so a light theme got a black hairline
    // border around a light bar.
    system_colors.applyPanelChrome(popup, self.panelPalette());
    system_colors.applyControlTheme(popup, self.panelPalette());

    // Create the Edit control inside the popup, leaving room on the right
    // for the match-count label ("3/17").
    const count_w: i32 = @intFromFloat(@round(64.0 * s));
    const edit = w32.CreateWindowExW(
        0,
        std.unicode.utf8ToUtf16LeStringLiteral("EDIT"),
        std.unicode.utf8ToUtf16LeStringLiteral(""),
        w32.WS_CHILD | w32.WS_VISIBLE_STYLE | w32.ES_AUTOHSCROLL,
        pad,
        pad,
        bar_w - pad * 2 - 2 - count_w,
        bar_h - pad * 2 - 2,
        popup,
        @ptrFromInt(@as(usize, SEARCH_EDIT_ID)),
        self.app.hinstance,
        null,
    ) orelse {
        _ = w32.DestroyWindow(popup);
        return;
    };

    // Right-aligned match-count label, filled by search_total /
    // search_selected actions (see setSearchTotal/setSearchSelected).
    self.search_count_label = w32.CreateWindowExW(
        0,
        std.unicode.utf8ToUtf16LeStringLiteral("STATIC"),
        std.unicode.utf8ToUtf16LeStringLiteral(""),
        w32.WS_CHILD | w32.WS_VISIBLE_STYLE | w32.SS_RIGHT | w32.SS_CENTERIMAGE,
        bar_w - pad - count_w,
        pad,
        count_w - pad,
        bar_h - pad * 2 - 2,
        popup,
        null,
        self.app.hinstance,
        null,
    );

    // Set a readable font (DPI-scaled)
    self.search_font = rampFont(type_ramp.body(s));
    if (self.search_font) |f| {
        _ = w32.SendMessageW(edit, w32.WM_SETFONT, @intFromPtr(f), 1);
        if (self.search_count_label) |label| {
            _ = w32.SendMessageW(label, w32.WM_SETFONT, @intFromPtr(f), 1);
        }
    }

    // Set GWLP_USERDATA on the popup so surfaceWndProc can route
    // WM_COMMAND (EN_CHANGE) and WM_CTLCOLOREDIT to this Surface.
    _ = w32.SetWindowLongPtrW(popup, w32.GWLP_USERDATA, @bitCast(@intFromPtr(self)));

    self.search_hwnd = popup;
    self.search_edit = edit;
}

/// Position the search popup at the top-right corner of the parent window.
fn positionSearchBar(self: *Surface) void {
    const popup = self.search_hwnd orelse return;
    const hwnd = self.parent_window.hwnd orelse return;
    var rect: w32.RECT = undefined;
    if (w32.GetWindowRect(hwnd, &rect) != 0) {
        const s = self.scale;
        const bar_width: i32 = @intFromFloat(@round(310.0 * s));
        const bar_height: i32 = @intFromFloat(@round(32.0 * s));
        const padding: i32 = @intFromFloat(@round(8.0 * s));
        const title_bar: i32 = @intFromFloat(@round(32.0 * s));
        // Position at top-right of the window, below the title bar
        _ = w32.MoveWindow(
            popup,
            rect.right - bar_width - padding,
            rect.top + title_bar + padding,
            bar_width,
            bar_height,
            1,
        );
    }
}

/// Handle text changes in the search edit control (EN_CHANGE).
pub fn handleSearchChange(self: *Surface) void {
    if (!self.core_surface_ready) return;
    const search = self.search_edit orelse return;

    // Get the current search text
    var wbuf: [512]u16 = undefined;
    const wlen: usize = @intCast(w32.GetWindowTextW(search, &wbuf, @intCast(wbuf.len)));

    // 512 units can need 1536 bytes: searching for a long CJK phrase used to
    // panic here rather than search (T990). Truncating keeps the search box a
    // search box.
    var utf8_buf: [1024]u8 = undefined;
    const utf8_len = utf16_text.toUtf8Truncating(&utf8_buf, wbuf[0..wlen]);

    // Need a null-terminated slice for performBindingAction
    var needle_buf: [1025]u8 = undefined;
    @memcpy(needle_buf[0..utf8_len], utf8_buf[0..utf8_len]);
    needle_buf[utf8_len] = 0;
    const needle: [:0]const u8 = needle_buf[0..utf8_len :0];

    _ = self.core_surface.performBindingAction(.{ .search = needle }) catch |err| {
        log.err("search error: {}", .{err});
    };
}

/// Handle key events in the search bar. Returns true if handled.
pub fn handleSearchKey(self: *Surface, vk: u16) bool {
    if (!self.core_surface_ready) return false;

    switch (vk) {
        w32.VK_RETURN => {
            // Enter = next match, Shift+Enter = previous match
            const shift = w32.GetKeyState(@as(i32, w32.VK_SHIFT)) < 0;
            const nav: input.Binding.Action = if (shift)
                .{ .navigate_search = .previous }
            else
                .{ .navigate_search = .next };
            _ = self.core_surface.performBindingAction(nav) catch |err| {
                log.err("navigate_search error: {}", .{err});
            };
            return true;
        },
        w32.VK_ESCAPE => {
            _ = self.core_surface.performBindingAction(.end_search) catch |err| {
                log.err("end_search error: {}", .{err});
            };
            return true;
        },
        else => return false,
    }
}

// -----------------------------------------------------------------------
// Command Palette
// -----------------------------------------------------------------------

/// The palette's static entries ARE the shared command registry (T189), in
/// registry order: `commands.zig` owns every command's name and what it
/// performs, and the menu system (T143) renders that same list in a
/// different shape. Neither surface can therefore offer a command the other
/// has never heard of — the drift that left hero mode out of the palette in
/// T57 while its keybind worked.
const palette_entries = commands.registry;

/// Cap on the config's command-palette-entry list the palette reads (bounds
/// the fixed-size palette_filtered index array). That list starts as
/// Ghostty's ~100 built-in defaults with the user's own appended after them,
/// so this is NOT a cap on the user's commands alone: at 64 (before T1752)
/// every command a user added fell past it and silently never showed.
pub const MAX_USER_PALETTE_ENTRIES = 512;

/// Palette indexes >= JUMP_BASE refer to the "Focus: <pane>" jump-entry
/// snapshot (T555). The base is FIXED (past the largest possible user
/// range) rather than stacked on the live user count, so a config reload
/// while the palette is open cannot re-map a jump index onto a command.
const JUMP_BASE: u16 = palette_entries.len + MAX_USER_PALETTE_ENTRIES;

/// Every entry the palette could possibly show at once.
const MAX_PALETTE_ENTRIES: usize =
    palette_entries.len + MAX_USER_PALETTE_ENTRIES + palette_jump.max_entries;

/// Palette indexes >= SHELL_BASE are rows of the "… with Shell" second step
/// (T3751): the snapshotted shell list, which replaces every other row while
/// it is up. Fixed past the jump range for the same reason JUMP_BASE is.
const SHELL_BASE: u16 = JUMP_BASE + palette_jump.max_entries;

/// Shells the second step lists at most (the catalog is a few Windows shells
/// plus one row per WSL distro).
const MAX_SHELL_ROWS: usize = 64;

comptime {
    // The shell step fills the same row array the command list does, and its
    // indexes must stay clear of the header sentinels below.
    std.debug.assert(MAX_SHELL_ROWS <= MAX_PALETTE_ENTRIES);
    std.debug.assert(@as(usize, SHELL_BASE) + MAX_SHELL_ROWS < 0xFFFE);
}

/// …plus the two section headers (T891), which are rows of the same list.
const MAX_PALETTE_ROWS: usize = MAX_PALETTE_ENTRIES + 2;

/// Sentinel rows for the "Recent" / "All Commands" headers (T891). They are
/// stored in `palette_filtered` like any other row so scrolling, hit-testing
/// and painting all count in the same units; they are never selectable and
/// never executable. The values sit above every real entry index, which is
/// bounded by `JUMP_BASE + palette_jump.max_entries`.
const PALETTE_HEADER_RECENT: u16 = 0xFFFF;
const PALETTE_HEADER_ALL: u16 = 0xFFFE;

fn paletteRowIsHeader(row: u16) bool {
    return row == PALETTE_HEADER_RECENT or row == PALETTE_HEADER_ALL;
}

/// One "Focus: <pane>" palette entry (T555): a live pane somewhere in the
/// app, named the way the Mac palette's jumpOptions name it. The pane is
/// held by its stable id rather than a pointer — a pane can be closed over
/// IPC while the palette is open, and a stale id resolves to nothing
/// instead of a freed pointer.
const JumpEntry = struct {
    /// The pane's stable id (`$GHOZTTY_PANE_ID`), arena-owned.
    pane_id: []const u8,
    /// The full label, `"Focus: <title>"`, arena-owned.
    label: []const u8,
    /// The `~`-abbreviated cwd (terminal) or location (viewer), arena-owned;
    /// null when there is nothing to say or the title already says it.
    subtitle: ?[]const u8,
    /// Set on a "Restart Pane with Shell: <shell>" row (T3752): the `--shell`
    /// spec to restart `pane_id` (this palette's own pane) with, instead of
    /// focusing it. Arena-owned.
    restart_spec: ?[]const u8 = null,
};

/// Palette indexes >= palette_entries.len refer to user-configured
/// command-palette-entry commands from the config, in order.
fn paletteEntryName(self: *const Surface, idx: u16) []const u8 {
    if (idx < palette_entries.len) {
        const entry = palette_entries[idx];
        // T89e: signal that quitting keeps persistent sessions alive.
        if (entry.quit_keep and self.app.config.@"session-persistence")
            return "Quit Ghoztty (keep sessions)";
        return entry.name;
    }
    if (idx >= SHELL_BASE) {
        const sidx = idx - SHELL_BASE;
        if (sidx >= self.palette_shell_entries.len) return "";
        return self.palette_shell_entries[sidx].label;
    }
    if (idx >= JUMP_BASE) {
        const jidx = idx - JUMP_BASE;
        if (jidx >= self.palette_jump_entries.len) return "";
        return self.palette_jump_entries[jidx].label;
    }
    const user = self.app.config.@"command-palette-entry".value.items;
    const uidx = idx - palette_entries.len;
    if (uidx >= user.len) return "";
    return user[uidx].title;
}

/// The history key for an entry (T891), or null for a row with no stable
/// identity. A built-in is keyed by its registry id rather than its display
/// name, so renaming a command (or the T89e quit rename, which happens while
/// the app is running) keeps its recency; a user's own command is keyed by
/// its config title behind a `user:` prefix, so it can never collide with an
/// id. A "Focus: <pane>" jump entry has no key at all — the pane it names is
/// gone tomorrow, and Mac's jump options carry no identifier either.
/// `buf` holds a composed `user:` key for the caller; a built-in's key is
/// its comptime tag name and does not touch it.
fn paletteEntryKey(
    self: *const Surface,
    idx: u16,
    buf: *[palette_order.max_key_len]u8,
) ?[]const u8 {
    if (idx < palette_entries.len) {
        const entry = palette_entries[idx];
        // The update rows are pinned above Recent and never join it (T1754);
        // recording them would only spend a history slot.
        if (commands.pinned(entry)) return null;
        return @tagName(entry.id);
    }
    if (idx >= JUMP_BASE) return null;
    const user = self.app.config.@"command-palette-entry".value.items;
    const uidx = idx - palette_entries.len;
    if (uidx >= user.len) return null;
    const title = user[uidx].title;
    const prefix = palette_order.user_key_prefix;
    // A title too long to key is simply not remembered (History.record
    // rejects an over-long key); truncating would merge two commands.
    if (prefix.len + title.len > buf.len) return null;
    @memcpy(buf[0..prefix.len], prefix);
    @memcpy(buf[prefix.len..][0..title.len], title);
    return buf[0 .. prefix.len + title.len];
}

fn paletteEntryAction(self: *const Surface, idx: u16) ?input.Binding.Action {
    if (idx < palette_entries.len) {
        // Locally handled kinds have no binding action; returning null
        // suppresses a misleading keybind hint.
        const entry = palette_entries[idx];
        return if (entry.kind == .binding) entry.action else null;
    }
    // Jump entries dispatch a focus, not a binding — no keybind hint.
    if (idx >= JUMP_BASE) return null;
    const user = self.app.config.@"command-palette-entry".value.items;
    const uidx = idx - palette_entries.len;
    if (uidx >= user.len) return null;
    return user[uidx].action;
}

/// The dimmed trailing text for a palette row — only jump entries carry one
/// (the pane's abbreviated cwd, T555).
fn paletteEntrySubtitle(self: *const Surface, idx: u16) ?[]const u8 {
    if (idx < JUMP_BASE or idx >= SHELL_BASE) return null;
    const jidx = idx - JUMP_BASE;
    if (jidx >= self.palette_jump_entries.len) return null;
    return self.palette_jump_entries[jidx].subtitle;
}

/// Free the jump-entry snapshot (palette close / surface deinit).
fn freePaletteJumpEntries(self: *Surface) void {
    self.palette_jump_entries = &.{};
    if (self.palette_jump_arena) |*arena| {
        arena.deinit();
        self.palette_jump_arena = null;
    }
}

/// End the "… with Shell" second step (T3751): back to the command list.
fn freePaletteShellStep(self: *Surface) void {
    self.palette_shell_target = null;
    self.palette_shell_entries = &.{};
    if (self.palette_shell_arena) |*arena| {
        arena.deinit();
        self.palette_shell_arena = null;
    }
}

/// Put the palette's search box cue back to what the current list holds.
fn setPaletteCue(self: *Surface) void {
    const edit = self.palette_edit orelse return;
    // Static strings: the cue is handed over by pointer.
    const text: [*:0]const u16 = if (self.palette_shell_target) |t| switch (t) {
        inline else => |v| std.unicode.utf8ToUtf16LeStringLiteral(comptime v.prompt()),
    } else std.unicode.utf8ToUtf16LeStringLiteral("Type a command...");
    _ = w32.SendMessageW(edit, 0x1501, 1, @bitCast(@intFromPtr(text))); // EM_SETCUEBANNER
}

/// Open the palette's second step for a "… with Shell" command (T3751): the
/// list becomes the installed shells (`SettingsWindow.installedShells`, the
/// same list Settings > Shell offers), the search box empties and its cue
/// names what the pick will open. Escape comes back to the command list.
fn enterPaletteShellStep(self: *Surface, target: commands.ShellTarget) void {
    self.freePaletteShellStep();
    self.palette_shell_arena = std.heap.ArenaAllocator.init(self.app.core_app.alloc);
    const arena = self.palette_shell_arena.?.allocator();
    const all = SettingsWindow.installedShells(self.app.core_app.alloc, arena) catch &.{};
    self.palette_shell_entries = all[0..@min(all.len, MAX_SHELL_ROWS)];
    self.palette_shell_target = target;
    log.info("palette: shell step for {s}, {d} shell(s)", .{ @tagName(target), self.palette_shell_entries.len });
    self.setPaletteCue();
    if (self.palette_edit) |edit| {
        // Fires EN_CHANGE, which re-filters into the shell list.
        _ = w32.SetWindowTextW(edit, std.unicode.utf8ToUtf16LeStringLiteral(""));
    }
    self.filterPaletteEntries("");
}

/// Open `target` on the shell `spec` names (T3751): the pick that ends the
/// palette's shell step. The new pane is built the way `+new-window`/`+split
/// --shell=<spec>` builds one (`IpcHandlers.shellPaneOverrides`), on the
/// window's local agent when session persistence has one. A Windows shell
/// starts in this pane's folder; a WSL one at `~` in its distro.
pub fn openWithShell(self: *Surface, target: commands.ShellTarget, spec: []const u8) void {
    const window = self.parent_window;
    if (window.remote_dialed != null) {
        // The list is this machine's shells; the rows are not offered here.
        log.warn("open with shell refused: window is on a remote machine", .{});
        return;
    }
    var arena_state = std.heap.ArenaAllocator.init(self.app.core_app.alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const new_window = target == .new_window or (target == .new_tab and window.isWorkspace());
    const conn: ?*remote_connection.Connection = if (new_window)
        (if (self.app.config.@"session-persistence") self.app.local_agent.sharedConnection() else null)
    else
        window.local_agent_conn;

    // T3754: the folder crosses only within its shell family. A Windows shell
    // opened from a Windows pane starts in that pane's folder; a WSL one
    // opened from a WSL pane in that pane's Linux folder (its OSC 7 report,
    // as `wsl --cd`); across families each starts in its own default.
    const child = apprt.ipc.shell_family.ofProgram(spec);
    const cwd: ?[]const u8 = if (child == .wsl) null else cwd: {
        const here: ?[]const u8 = if (window.local_agent_conn) |c|
            Window.inheritedCwd(arena, c, self)
        else
            null;
        const folder = here orelse self.livePwd(arena) orelse self.pwd orelse break :cwd null;
        break :cwd self.inheritFolder(arena, .windows, folder);
    };
    const wsl_folder: ?[]const u8 = if (child == .wsl)
        self.inheritFolder(arena, .wsl, self.reportedPwd(arena) orelse self.pwd)
    else
        null;

    var ov = IpcHandlers.shellPaneOverrides(self.app, arena, conn, spec, cwd, wsl_folder) catch |err| {
        log.warn("open with shell failed err={}", .{err});
        return;
    };
    log.info("open with shell target={s} spec={s} agent={}", .{ @tagName(target), spec, conn != null });

    if (new_window) {
        _ = self.app.createWindow(.{ .surface_overrides = &ov }) catch |err| {
            log.warn("open with shell: new window failed err={}", .{err});
        };
        return;
    }
    window.pending_surface_overrides = &ov;
    defer window.pending_surface_overrides = null;
    switch (target) {
        .new_tab => _ = window.addTab() catch |err| {
            log.warn("open with shell: new tab failed err={}", .{err});
        },
        .split_right, .split_down => {
            const pv = self.pane_view orelse return;
            const dir: Window.SplitDirection = if (target == .split_right) .right else .down;
            _ = window.newSplitAt(pv, dir, 0.5) catch |err| {
                log.warn("open with shell: split failed err={}", .{err});
            };
        },
        .new_window => unreachable,
    }
}

/// Snapshot one "Focus: <pane>" entry per live pane across every window
/// (T555) — taken when the palette opens, exactly when Mac's `jumpOptions`
/// computes. Quick terminals are skipped (not addressable targets, same as
/// `+list`). Allocation failure degrades to a palette with fewer or no jump
/// entries, never an error the user sees.
fn buildPaletteJumpEntries(self: *Surface) void {
    self.freePaletteJumpEntries();
    self.palette_jump_arena = std.heap.ArenaAllocator.init(self.app.core_app.alloc);
    const arena = self.palette_jump_arena.?.allocator();

    var home_buf: [512]u8 = undefined;
    const home: ?[]const u8 = internal_os.home(&home_buf) catch null;

    var entries = std.ArrayList(JumpEntry).initCapacity(arena, 16) catch return;

    // "Restart Pane with Shell: <shell>" (T3752), one row per installed shell,
    // for the pane this palette was opened on. Rows rather than a nested list:
    // typing "restart" or a shell's name finds them the way "Focus:" rows are
    // found. Snapshotted here, like the jump rows, so the list is the one on
    // the box when the palette opened.
    restart: {
        const pv = self.pane_view orelse break :restart;
        if (!pane_restart.offered(pv)) break :restart;
        const shells = pane_restart.installedChoices(arena) catch break :restart;
        for (shells) |c| {
            if (entries.items.len >= palette_jump.max_entries) break;
            entries.append(arena, .{
                .pane_id = arena.dupe(u8, self.paneId()) catch break :restart,
                .label = restart_shell.paletteLabel(arena, c) catch break :restart,
                .subtitle = null,
                .restart_spec = c.spec,
            }) catch break :restart;
        }
    }

    outer: for (self.app.windows.items) |window| {
        if (window.is_quick_terminal) continue;
        for (0..window.tab_count) |t| {
            // The tab title, for panes that have none of their own.
            const tab_title: []const u8 = std.unicode.utf16LeToUtf8Alloc(
                arena,
                window.tab_titles[t][0..window.tab_title_lens[t]],
            ) catch "";

            var it = window.tab_trees[t].iterator();
            while (it.next()) |entry| {
                if (entries.items.len >= palette_jump.max_entries) break :outer;
                const pane = entry.view;

                var title: []const u8 = undefined;
                var location: ?[]const u8 = null;
                if (pane.surface()) |s| {
                    title = palette_jump.displayTitle(s.getTitle(), tab_title);
                    // Live OS cwd first, OSC-7 cache second — the same
                    // composition as `+list` and the tab tooltip (T185).
                    location = s.livePwd(arena) orelse s.pwd;
                } else if (pane.viewer()) |v| {
                    title = palette_jump.displayTitle(v.title, tab_title);
                    location = v.location;
                } else continue;

                var tip_buf: [tab_tooltip.max_len]u8 = undefined;
                const sub: ?[]const u8 = if (location) |loc|
                    palette_jump.subtitle(&tip_buf, loc, home, title)
                else
                    null;

                const label = std.mem.concat(arena, u8, &.{
                    palette_jump.prefix, title,
                }) catch break :outer;
                entries.append(arena, .{
                    .pane_id = arena.dupe(u8, pane.paneId()) catch break :outer,
                    .label = label,
                    .subtitle = if (sub) |s2| arena.dupe(u8, s2) catch null else null,
                }) catch break :outer;
            }
        }
    }
    self.palette_jump_entries = entries.items;
}

/// Child window ID for the palette edit control.
pub const PALETTE_EDIT_ID: u16 = 200;

/// Layout constants for the palette list (unscaled, multiply by self.scale).
/// The query box is tall enough for its 20 px light face (T2885, Mac's
/// size): Segoe UI's line is about 1.33 em, 27 px, so 28 holds it without
/// clipping a descender, and the list starts one `pad` below it.
pub const PALETTE_PAD: f32 = 8.0;
pub const PALETTE_EDIT_H: f32 = 28.0;
pub const PALETTE_LIST_TOP: f32 = PALETTE_PAD + PALETTE_EDIT_H + PALETTE_PAD;
pub const PALETTE_ITEM_HEIGHT: f32 = 28.0;

/// Toggle the command palette visibility.
pub fn setCommandPaletteActive(self: *Surface, active: bool) void {
    if (active) {
        // Close search bar if open (mutual exclusion)
        if (self.search_active) {
            self.setSearchActive(false, &[_:0]u8{});
        }
        self.palette_active = true;
        self.ensureCommandPalette();
        // Every open starts on the command list (T3751).
        self.freePaletteShellStep();
        self.setPaletteCue();
        // Snapshot the "Focus: <pane>" jump entries at open (T555) — the
        // moment Mac's jumpOptions computes.
        self.buildPaletteJumpEntries();
        if (self.palette_hwnd) |popup| {
            self.positionCommandPalette();
            self.filterPaletteEntries("");
            _ = w32.ShowWindow(popup, w32.SW_SHOW);
            if (self.palette_edit) |edit| {
                _ = w32.SetWindowTextW(edit, std.unicode.utf8ToUtf16LeStringLiteral(""));
                _ = w32.SetFocus(edit);
            }
        }
    } else {
        self.palette_active = false;
        self.freePaletteJumpEntries();
        self.freePaletteShellStep();
        if (self.palette_hwnd) |popup| {
            _ = w32.ShowWindow(popup, 0); // SW_HIDE
        }
        if (self.hwnd) |hwnd| {
            App.deferSetFocus(hwnd); // T48
        }
    }
}

/// Create the command palette popup if it doesn't exist.
///
/// NOT an overlay, and deliberately not healed (T721) — same reasoning as
/// `ensureSearchBar` above, with `WM_ACTIVATE`/`WA_INACTIVE` doing the
/// dismissing instead of `EN_KILLFOCUS`. See `overlay_zorder.zig`.
fn ensureCommandPalette(self: *Surface) void {
    if (self.palette_hwnd != null) return;

    const s = self.scale;
    const pal_w: i32 = @intFromFloat(@round(500.0 * s));
    const pal_h: i32 = @intFromFloat(@round(450.0 * s));
    const pad: i32 = @intFromFloat(@round(PALETTE_PAD * s));
    const edit_h: i32 = @intFromFloat(@round(PALETTE_EDIT_H * s));

    const popup = w32.CreateWindowExW(
        w32.WS_EX_TOOLWINDOW,
        App.PALETTE_CLASS_NAME,
        std.unicode.utf8ToUtf16LeStringLiteral(""),
        w32.WS_POPUP | w32.WS_BORDER,
        0,
        0,
        pal_w,
        pal_h,
        self.parent_window.hwnd orelse return,
        null,
        self.app.hinstance,
        null,
    ) orelse return;

    // The popup's frame follows the same surface its body paints from
    // (T563) - it was pinned dark, so a light theme got a black hairline
    // border around a light bar.
    system_colors.applyPanelChrome(popup, self.panelPalette());
    system_colors.applyControlTheme(popup, self.panelPalette());

    // Create the search edit at the top (DPI-scaled)
    const edit = w32.CreateWindowExW(
        0,
        std.unicode.utf8ToUtf16LeStringLiteral("EDIT"),
        std.unicode.utf8ToUtf16LeStringLiteral(""),
        w32.WS_CHILD | w32.WS_VISIBLE_STYLE | w32.ES_AUTOHSCROLL,
        pad,
        pad,
        pal_w - pad * 2 - 2,
        edit_h,
        popup,
        @ptrFromInt(@as(usize, PALETTE_EDIT_ID)),
        self.app.hinstance,
        null,
    ) orelse {
        _ = w32.DestroyWindow(popup);
        return;
    };

    // Set font (DPI-scaled) — stored for cleanup in deinit
    self.palette_font = rampFont(paletteInputRamp(s));
    if (self.palette_font) |f| {
        _ = w32.SendMessageW(edit, w32.WM_SETFONT, @intFromPtr(f), 1);
    }

    // Set placeholder text via EM_SETCUEBANNER
    const placeholder = std.unicode.utf8ToUtf16LeStringLiteral("Type a command...");
    _ = w32.SendMessageW(edit, 0x1501, 1, @bitCast(@intFromPtr(placeholder))); // EM_SETCUEBANNER

    // Store surface pointer for message routing
    _ = w32.SetWindowLongPtrW(popup, w32.GWLP_USERDATA, @bitCast(@intFromPtr(self)));

    self.palette_hwnd = popup;
    self.palette_edit = edit;
}

/// Position the command palette centered at the top of the parent window.
fn positionCommandPalette(self: *Surface) void {
    const popup = self.palette_hwnd orelse return;
    const hwnd = self.parent_window.hwnd orelse return;
    var rect: w32.RECT = undefined;
    if (w32.GetWindowRect(hwnd, &rect) != 0) {
        const s = self.scale;
        const win_width = rect.right - rect.left;
        const pal_width: i32 = @intFromFloat(@round(500.0 * s));
        const pal_height: i32 = @intFromFloat(@round(450.0 * s));
        const title_bar: i32 = @intFromFloat(@round(40.0 * s));
        const x = rect.left + @divTrunc(win_width - pal_width, 2);
        const y = rect.top + title_bar;
        _ = w32.MoveWindow(popup, x, y, pal_width, pal_height, 1);
    }
}

/// Filter palette entries by a case-insensitive substring match, then order
/// them the way Mac's `commandSections` does (T891): the ten most recently
/// used first in recency order, everything else alphabetically, and a row
/// found only by a hidden keyword behind all of those (T2173). With no
/// filter the two groups carry "Recent" / "All Commands" headers; with a
/// filter the same order is shown flat, which is what Mac's query path does.
fn filterPaletteEntries(self: *Surface, filter: []const u8) void {
    // The "… with Shell" second step (T3751): only the shells, in the
    // catalog's own order (the order Settings > Shell lists them), matched by
    // a case-insensitive substring of their label. No sections, no history.
    if (self.palette_shell_target != null) {
        var count: u16 = 0;
        for (self.palette_shell_entries, 0..) |entry, i| {
            if (filter.len != 0 and std.ascii.indexOfIgnoreCase(entry.label, filter) == null) continue;
            self.palette_filtered[count] = @intCast(SHELL_BASE + i);
            count += 1;
        }
        self.palette_count = count;
        self.palette_selected = 0;
        if (self.palette_hwnd) |popup| _ = w32.InvalidateRect(popup, null, 1);
        return;
    }

    // The surviving candidates, in index order, with what ordering needs.
    var idxs: [MAX_PALETTE_ENTRIES]u16 = undefined;
    var items: [MAX_PALETTE_ENTRIES]palette_order.Item = undefined;
    var n: usize = 0;
    // The pinned section (T1754), in registry order: Mac's `updateOptions`,
    // listed above everything and never sorted in with it.
    var pinned: [palette_entries.len]u16 = undefined;
    var pinned_n: u16 = 0;

    // A conditional command is listed only while its target exists (T1676):
    // the update rows are absent unless an offer is pending.
    const state: commands.State = .{
        .update_pending = self.app.pendingUpdate() != null,
        .agent_update_pending = self.app.pendingAgentUpdate() != null,
        .local_window = self.parent_window.remote_dialed == null,
    };
    for (palette_entries, 0..) |entry, i| {
        if (!commands.available(entry, state)) continue;
        if (!commands.matches(entry, filter)) continue;
        const idx: u16 = @intCast(i);
        if (commands.pinned(entry)) {
            pinned[pinned_n] = idx;
            pinned_n += 1;
            continue;
        }
        idxs[n] = idx;
        items[n] = .{
            .title = self.paletteEntryName(idx),
            .key = @tagName(entry.id),
            .keyword_only = commands.keywordOnly(entry, filter),
        };
        n += 1;
    }
    // The config's command-palette-entry list: Ghostty's defaults, then the
    // user's own. A default the registry above already offers is skipped
    // (T1752) — it would be the same command listed twice — and so is any
    // command whose action win32 acknowledges but does not perform (T1753).
    const user = self.app.config.@"command-palette-entry".value.items;
    const user_len = @min(user.len, MAX_USER_PALETTE_ENTRIES);
    if (user.len > MAX_USER_PALETTE_ENTRIES) {
        log.warn("command palette: showing {d} of {d} command-palette-entry commands", .{ user_len, user.len });
    }
    for (user[0..user_len], 0..) |entry, i| {
        if (filter.len != 0 and std.ascii.indexOfIgnoreCase(entry.title, filter) == null) continue;
        if (commands.coversDefault(entry)) continue;
        if (!commands.isSupported(entry)) continue;
        const idx: u16 = @intCast(palette_entries.len + i);
        idxs[n] = idx;
        // The history key is `user:<title>`; the Item matches it in place.
        // A title too long to key is not remembered (History.record rejects
        // it), so it is given no key rather than a truncated one.
        const keyable = palette_order.user_key_prefix.len + entry.title.len <= palette_order.max_key_len;
        items[n] = .{
            .title = entry.title,
            .key = if (keyable) entry.title else null,
            .user = true,
        };
        n += 1;
    }
    // "Focus: <pane>" jump entries (T555). The filter also matches the
    // SUBTITLE, so panes can be found by directory; they sort by title with
    // everything else (Mac folds `jumpOptions` into the same sort) and never
    // enter Recent.
    for (self.palette_jump_entries, 0..) |entry, i| {
        if (!palette_jump.matches(filter, entry.label, entry.subtitle)) continue;
        idxs[n] = @intCast(JUMP_BASE + i);
        items[n] = .{ .title = entry.label, .key = null };
        n += 1;
    }

    var ordered: [MAX_PALETTE_ENTRIES]u16 = undefined;
    const recent_n = palette_order.arrange(items[0..n], self.app.paletteHistory(), ordered[0..n]);

    const headers = filter.len == 0 and recent_n > 0;
    var count: u16 = 0;
    // Mac's update section has no title: its rows simply come first.
    for (pinned[0..pinned_n]) |idx| {
        self.palette_filtered[count] = idx;
        count += 1;
    }
    if (headers) {
        self.palette_filtered[count] = PALETTE_HEADER_RECENT;
        count += 1;
    }
    for (ordered[0..recent_n]) |o| {
        self.palette_filtered[count] = idxs[o];
        count += 1;
    }
    if (headers and n > recent_n) {
        self.palette_filtered[count] = PALETTE_HEADER_ALL;
        count += 1;
    }
    for (ordered[recent_n..n]) |o| {
        self.palette_filtered[count] = idxs[o];
        count += 1;
    }

    self.palette_count = count;
    // Never a header, and on an empty query not an update row either (T1754).
    self.palette_selected = palette_order.firstSelection(pinned_n, headers, filter.len != 0, count);
    // Trigger repaint of the list area
    if (self.palette_hwnd) |popup| {
        _ = w32.InvalidateRect(popup, null, 1);
    }
}

/// Handle text changes in the palette search edit (EN_CHANGE).
pub fn handlePaletteChange(self: *Surface) void {
    const edit = self.palette_edit orelse return;

    var wbuf: [256]u16 = undefined;
    const wlen: usize = @intCast(w32.GetWindowTextW(edit, &wbuf, @intCast(wbuf.len)));

    // Same shape as the Activity Monitor's filter (T989) and the machine
    // chooser's (T990): 256 units can need 768 bytes, so a long non-ASCII
    // palette query panicked here. Truncating filters on what fits.
    var utf8_buf: [512]u8 = undefined;
    const utf8_len = utf16_text.toUtf8Truncating(&utf8_buf, wbuf[0..wlen]);

    self.filterPaletteEntries(utf8_buf[0..utf8_len]);
}

/// Move the palette selection by one row in `delta`'s direction, stepping
/// OVER a section header (T891): a header is a label, not a command, so
/// arrowing through the list must not stop on one — and must not be able to
/// leave the selection on one at either end.
fn movePaletteSelection(self: *Surface, delta: i32) void {
    if (self.palette_count == 0) return;
    var next: i32 = @as(i32, self.palette_selected) + delta;
    while (next >= 0 and next < @as(i32, self.palette_count)) : (next += delta) {
        if (paletteRowIsHeader(self.palette_filtered[@intCast(next)])) continue;
        self.palette_selected = @intCast(next);
        if (self.palette_hwnd) |popup| {
            _ = w32.InvalidateRect(popup, null, 1);
        }
        return;
    }
}

/// The absolute palette row painted under popup client `y`, or null for no
/// row. Maps through the list's scroll (T1671): before it, the click took
/// the VISUAL row as the absolute one, so once the list had scrolled a click
/// ran the command `scroll_offset` rows further down.
pub fn paletteRowAtY(self: *const Surface, hwnd: w32.HWND, y: i32) ?u16 {
    var client_rect: w32.RECT = undefined;
    if (w32.GetClientRect(hwnd, &client_rect) == 0) return null;
    const s = self.scale;
    const item_height: i32 = @intFromFloat(@round(PALETTE_ITEM_HEIGHT * s));
    const list_top: i32 = @intFromFloat(@round(PALETTE_LIST_TOP * s));
    const max_visible = palette_order.maxVisible(client_rect.bottom, list_top, item_height);
    return palette_order.rowAtY(y, list_top, item_height, max_visible, self.palette_selected, self.palette_count);
}

/// A click on a palette row (App.zig's `WM_LBUTTONDOWN`): a header row is
/// not a command, so clicking one changes nothing at all.
pub fn clickPaletteRow(self: *Surface, row: u16) void {
    if (row >= self.palette_count) return;
    if (paletteRowIsHeader(self.palette_filtered[row])) return;
    self.palette_selected = row;
    self.executePaletteSelection();
}

/// Handle key events in the command palette. Returns true if handled.
pub fn handlePaletteKey(self: *Surface, vk: u16) bool {
    switch (vk) {
        w32.VK_ESCAPE => {
            // From the shell step, back to the command list (T3751); from
            // the command list, close.
            if (self.palette_shell_target != null) {
                log.info("palette: shell step dismissed, back to the command list", .{});
                self.freePaletteShellStep();
                self.setPaletteCue();
                if (self.palette_edit) |edit| {
                    _ = w32.SetWindowTextW(edit, std.unicode.utf8ToUtf16LeStringLiteral(""));
                }
                self.filterPaletteEntries("");
                return true;
            }
            self.setCommandPaletteActive(false);
            return true;
        },
        w32.VK_RETURN => {
            self.executePaletteSelection();
            return true;
        },
        w32.VK_UP => {
            self.movePaletteSelection(-1);
            return true;
        },
        w32.VK_DOWN => {
            self.movePaletteSelection(1);
            return true;
        },
        else => return false,
    }
}

/// Perform a registry command (T189). THE dispatch path for every command
/// surface — the palette today, the menu system tomorrow (T143/T190) — so a
/// command cannot behave one way when picked from a menu and another way
/// when picked from the palette.
///
/// Binding commands go through `performBindingAction`, exactly as their
/// keybind would. The rest are apprt-local because there is no binding to
/// perform.
pub fn performCommand(self: *Surface, id: commands.Id) void {
    if (!self.core_surface_ready) {
        // Never silently (T2356): a command the user picked must answer or
        // say why it did not. `Window.performMenuCommand` routes around a
        // terminal that is not up yet, so this should not happen.
        log.warn("command dropped id={s}: terminal not ready", .{@tagName(id)});
        return;
    }
    const cmd = commands.get(id);
    switch (cmd.kind) {
        // Opened locally via the machine chooser, not through a binding
        // action (there is none) — the T22c decision-4 path.
        .remote => {
            log.info("machine chooser: opening via command surface", .{});
            self.parent_window.openMachineChooser();
        },

        // The Activity Monitor panel (T285/T295), also apprt-local. Mac's
        // palette entry opens it on the window's OWN connection when there is
        // one and the LOCAL source otherwise
        // (RemoteActivityMonitor.openFromPalette:132-141).
        .activity => self.parent_window.openActivityMonitor(),

        // Build provenance of this running instance (T52).
        .about => self.showAboutDialog(),

        // The bundled release notes for everything that landed since the
        // version this user was last running (T624). Mac's menu entry opens
        // the same window (AppDelegate.showWhatsNew).
        .whats_new => WhatsNewWindow.open(self.parent_window),

        // Take the update the app is already holding (T1673). The offer was
        // made at some point in the past — possibly days ago, possibly to a
        // balloon nobody saw — and this row is the persistent way back to it.
        // `offerUpdate` raises the same "Install and Restart" / "Later"
        // dialog a balloon click does, so the two routes to the same decision
        // cannot present it differently. It returns false only when there is
        // nothing installable, which is the one case where re-checking is the
        // honest thing to do.
        .install_update => if (!self.app.offerUpdate()) self.app.startUpdateCheck(.manual),

        // "Cancel or Skip Update" (T1754): put the offer away until the next
        // one, as Mac's palette row does.
        .dismiss_update => self.app.dismissUpdate(),

        // The two user-invoked restarts (T1804). What is asked first, and in
        // which words, is `app_restart.zig`; the restart itself is App's.
        .restart_app => self.app.requestRestart(.app, self.parent_window, self.hwnd),
        .restart_app_and_agent => self.app.requestRestart(.app_and_agent, self.parent_window, self.hwnd),

        // The waiting background-process update (T1068): explain it, and
        // install it now only if the user says so (`App.offerAgentUpdate`).
        .install_agent_update => self.app.offerAgentUpdate(self.parent_window, self.hwnd),

        // The Agent Integrations management window (T871): per-agent state
        // rows with Set Up / Update / Uninstall, probing off-thread. Mac's
        // palette entry opens the same window
        // (AppDelegate+Setup → AgentIntegrationsController.show).
        .claude => AgentIntegrationsDialog.open(
            self.app,
            self.parent_window.hwnd,
            self.parent_window.scale,
            self.hwnd,
        ),

        // The docs, in the default browser (macOS "Ghoztty Help").
        .help => self.app.openUrl(commands.help_url),

        // Report a Problem… (T4113): note, then the report goes up.
        .report_problem => crash_auto_send.reportProblem(
            self.app,
            self.parent_window.hwnd,
            self.parent_window.scale,
            self.hwnd,
        ),

        // The three viewer palette entries (T396; Mac ViewerCommands.swift).
        .viewer_open_file => self.viewerOpenFilePrompt(),
        .viewer_open_url => RenameDialog.open(self.parent_window, .viewer_url, self),
        .viewer_open_browser => self.openViewerSplitBeside("about:blank", true),

        // "… with Shell" (T3751): reached from anywhere but the palette, it
        // opens the palette straight onto its shell step.
        .with_shell => {
            self.setCommandPaletteActive(true);
            self.enterPaletteShellStep(cmd.shell_target);
        },

        .binding => {
            // So the fullscreen log names the menu or palette, not a key
            // (T2011). The toggle consumes the hint.
            if (cmd.action == .toggle_fullscreen) self.parent_window.fullscreen_trigger_hint = .command;
            _ = self.core_surface.performBindingAction(cmd.action) catch |err| {
                log.err("command action error id={s} err={}", .{ @tagName(id), err });
            };
        },
    }
}

/// "Viewer: Open File in Pane…" (T396): a standard open-file dialog, then
/// the chosen file in a viewer split beside this pane (Mac's `NSOpenPanel`
/// sheet, `ViewerCommands.openFileFromPalette`). `GetOpenFileNameW` is
/// modal to the owner but runs a real message loop, so posted window
/// messages — the IPC server's `WM_APP_IPC` among them — keep dispatching
/// while it is up.
fn viewerOpenFilePrompt(self: *Surface) void {
    const owner = self.parent_window.hwnd orelse return;
    var file_buf: [4096:0]u16 = undefined;
    file_buf[0] = 0;
    var ofn: w32.OPENFILENAMEW = .{
        .hwndOwner = owner,
        .lpstrFile = &file_buf,
        .nMaxFile = file_buf.len,
        .lpstrTitle = std.unicode.utf8ToUtf16LeStringLiteral(
            "Choose a markdown or text file to view",
        ),
        .Flags = w32.OFN_FILEMUSTEXIST | w32.OFN_PATHMUSTEXIST |
            w32.OFN_HIDEREADONLY | w32.OFN_NOCHANGEDIR | w32.OFN_EXPLORER,
    };
    // Zero is both "cancelled" and "failed"; neither opens a pane.
    if (w32.GetOpenFileNameW(&ofn) == 0) return;
    const wlen = std.mem.indexOfSentinel(u16, 0, &file_buf);
    var utf8_buf: [std.fs.max_path_bytes]u8 = undefined;
    // All or nothing (T990): half a path names a different file, or nothing.
    const len = utf16_text.toUtf8AllOrNothing(&utf8_buf, file_buf[0..wlen]);
    if (len == 0) return;
    self.openViewerSplitBeside(utf8_buf[0..len], false);
}

/// Open a viewer split to the RIGHT of this pane showing `location`, with
/// this pane's working directory as the viewer's origin directory — the
/// shared tail of the three T396 palette entries, mirroring Mac's
/// `ViewerCommands.openViewer` (which seeds `surfaceView.pwd` the same
/// way). `focus_address` puts the caret in the new pane's address field
/// once the deferred pane focus has landed ("Open Browser Pane"'s caret
/// contract).
pub fn openViewerSplitBeside(self: *Surface, location: []const u8, focus_address: bool) void {
    const pv = self.pane_view orelse return;
    const alloc = self.app.core_app.alloc;
    // `livePwd` answers null when OSC 7 has reported (the cache is live)
    // or when the OS read fails — the cached value is the fallback either
    // way. The `Open` strings are borrowed (the pane dupes what it keeps),
    // so the live read is freed here.
    const live = self.livePwd(alloc);
    defer if (live) |p| alloc.free(p);
    const origin: ?[]const u8 = if (live) |p| p else if (self.pwd) |p| p else null;
    // A viewer side pane leaves the caret where it was (T3748; Mac
    // `newViewerSplit` never moves focus): a banner link's side pane and the
    // palette's Open File / Open URL keep the keyboard in this pane and
    // feature the new one. Only "Open Browser Pane" takes the caret, because
    // its whole point is typing an address (Mac `focusAddressBar`).
    const window = self.parent_window;
    window.split_background = !focus_address;
    defer window.split_background = false;
    const pane = window.newViewerSplitAt(pv, .right, 0.5, .{
        .location = location,
        .origin_directory = origin,
    }) catch |err| {
        log.warn("palette viewer split failed err={}", .{err});
        return;
    } orelse return;
    // The split queued a deferred SetFocus at the new pane (T48); this
    // post lands BEHIND it in the queue, so the caret reaches the address
    // field after the pane focus rather than being stolen by it (Mac
    // defers with `DispatchQueue.main.async` for the same reason).
    if (focus_address) {
        if (pane.viewer()) |v| {
            if (v.hwnd) |h| _ = w32.PostMessageW(h, ViewerPane.WM_APP_VIEWER_FOCUS_ADDRESS, 0, 0);
        }
    }
}

/// Execute the currently selected palette entry.
pub fn executePaletteSelection(self: *Surface) void {
    if (!self.core_surface_ready) return;
    if (self.palette_selected >= self.palette_count) return;

    const entry_idx = self.palette_filtered[self.palette_selected];
    // A section header is a label (T891), never a command.
    if (paletteRowIsHeader(entry_idx)) return;
    log.debug("palette: run row {d} '{s}'", .{ entry_idx, self.paletteEntryName(entry_idx) });

    // A shell in the "… with Shell" step (T3751). The spec is copied out
    // before the close frees the snapshot that owns it.
    if (entry_idx >= SHELL_BASE) {
        const target = self.palette_shell_target orelse return;
        const sidx = entry_idx - SHELL_BASE;
        if (sidx >= self.palette_shell_entries.len) return;
        var spec_buf: [std.fs.max_path_bytes]u8 = undefined;
        const src = self.palette_shell_entries[sidx].spec;
        if (src.len > spec_buf.len) return;
        @memcpy(spec_buf[0..src.len], src);
        self.setCommandPaletteActive(false);
        self.openWithShell(target, spec_buf[0..src.len]);
        return;
    }

    // A "… with Shell" command is a second step, not an action (T3751): the
    // palette stays open and lists the shells. Remembered as used, like any
    // command the user picked.
    if (entry_idx < palette_entries.len and palette_entries[entry_idx].kind == .with_shell) {
        var kb: [palette_order.max_key_len]u8 = undefined;
        if (self.paletteEntryKey(entry_idx, &kb)) |key| self.app.recordPaletteUse(key);
        self.enterPaletteShellStep(palette_entries[entry_idx].shell_target);
        return;
    }

    // Remember it as recently used BEFORE performing it: the command may
    // close this surface (Close Window, Quit), and a store written after
    // that would never be written at all. A jump entry has no key and is
    // never remembered.
    var key_buf: [palette_order.max_key_len]u8 = undefined;
    if (self.paletteEntryKey(entry_idx, &key_buf)) |key| {
        self.app.recordPaletteUse(key);
    }

    // A "Focus: <pane>" jump entry (T555). The pane id is copied out BEFORE
    // the close — closing frees the jump-entry arena — and re-resolved by
    // identity, so a pane closed while the palette was open dissolves into a
    // no-op rather than a dangling pointer. The focus itself is the ONE
    // focus implementation (`IpcHandlers.focusTarget`), the same path a
    // `ghoztty://focus/<target>` link and the CLI take.
    if (entry_idx >= JUMP_BASE) {
        const jidx = entry_idx - JUMP_BASE;
        if (jidx >= self.palette_jump_entries.len) {
            self.setCommandPaletteActive(false);
            return;
        }
        var id_buf: pane_id_mod.Buf = undefined;
        const src = self.palette_jump_entries[jidx].pane_id;
        if (src.len > id_buf.len) {
            self.setCommandPaletteActive(false);
            return;
        }
        @memcpy(id_buf[0..src.len], src);
        const id = id_buf[0..src.len];
        // A "Restart Pane with Shell" row (T3752): copy the spec out too,
        // then queue the restart - deferred, since this surface is the one
        // being replaced.
        if (self.palette_jump_entries[jidx].restart_spec) |spec_src| {
            var spec_buf: [256]u8 = undefined;
            if (spec_src.len > spec_buf.len) {
                self.setCommandPaletteActive(false);
                return;
            }
            @memcpy(spec_buf[0..spec_src.len], spec_src);
            self.setCommandPaletteActive(false);
            pane_restart.request(self.app, id, spec_buf[0..spec_src.len]);
            return;
        }
        self.setCommandPaletteActive(false);
        const target = self.app.ipcLookup(id) orelse return;
        IpcHandlers.focusTarget(target);
        return;
    }

    // Close the palette first.
    self.setCommandPaletteActive(false);

    // A registry entry runs through the shared command dispatch (T189), so
    // the palette and the menu perform it identically.
    if (entry_idx < palette_entries.len) {
        self.performCommand(palette_entries[entry_idx].id);
        return;
    }

    // Below the registry are the user's own `command-palette-entry`
    // commands, which are always binding actions.
    const action = self.paletteEntryAction(entry_idx) orelse return;

    // Execute the action
    _ = self.core_surface.performBindingAction(action) catch |err| {
        log.err("palette action error: {}", .{err});
    };
}

/// Show the About box: build provenance of THIS running instance (T52) —
/// the same answer as the IPC `version` verb, one dialog away. The modal
/// ConfirmDialog pumps its own message loop, so this is WndProc-safe
/// (unlike a Condition.wait — the T48 lesson).
pub fn showAboutDialog(self: *Surface) void {
    var arena_state = std.heap.ArenaAllocator.init(self.app.core_app.alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const prov = provenance.collect(arena) catch return;

    // The message is the name and Mac's tagline; the facts are LABELLED ROWS
    // under it (T1556), the way Mac's About panel lays them out. A tip build's
    // Version row says "Tip Release" and its raw build id moves to a Build
    // row, so nothing the old text block said is lost.
    //
    // Every row is a fact about THIS process (T1205). The old box put the
    // running build's version next to the ON-DISK file's mtime, so a window
    // running yesterday's build read as freshly updated — the user checked
    // About to confirm an install had worked and it told them the opposite of
    // the truth. The file's date is still shown, but only inside the
    // stale-build paragraph, where it is labelled as the other build's. That
    // paragraph is the message's second half when it applies: it is the
    // reason the box carries a warning icon and a Restart button, so it reads
    // first, above the rows.
    const text = std.fmt.allocPrint(
        arena,
        "Ghoztty\nFast, native, feature-rich terminal emulator pushing modern features.{s}",
        .{
            if (prov.newer_build_installed) stale: {
                break :stale std.fmt.allocPrint(
                    arena,
                    "\n\nA newer build was installed {s}.\nThis window is still running the older one — Windows cannot replace a running program.\n\nRestart Ghoztty to use the new build. Your sessions come back.",
                    .{prov.exe_modified},
                ) catch "";
            } else "",
        },
    ) catch return;
    const text_w = std.unicode.utf8ToUtf16LeAllocZ(arena, text) catch return;

    var row_store: [about_rows.max_rows]ConfirmDialog.Row = undefined;
    const rows: []const ConfirmDialog.Row = rows: {
        var built: [about_rows.max_rows]about_rows.Row = undefined;
        const pid = std.fmt.allocPrint(arena, "{d}", .{prov.pid}) catch break :rows &.{};
        const model = about_rows.build(.{
            .version = prov.version,
            .commit = prov.commit,
            .mode = prov.mode,
            .runtime = prov.runtime,
            .pid = pid,
            .started = prov.started,
            .exe = prov.exe,
        }, &built);
        var n: usize = 0;
        for (model) |m| {
            const label = std.unicode.utf8ToUtf16LeAllocZ(arena, m.label) catch continue;
            const value = std.unicode.utf8ToUtf16LeAllocZ(arena, m.value) catch continue;
            row_store[n] = .{ .label = label, .value = value };
            n += 1;
        }
        break :rows row_store[0..n];
    };

    // The links this build earns (T714). Mac's About panel links its version
    // row at the release that carries it and its commit row at the fork's
    // history, and offers Docs and GitHub buttons; this box had none of that,
    // so there was no way from the app to the release it is running. A tip
    // build has no release page and an unstamped build has no commit page, so
    // the row is what `about_links` says it is, never a dead link.
    var link_store: [about_links.max_links]ConfirmDialog.Link = undefined;
    const links: []const ConfirmDialog.Link = links: {
        var built: [about_links.max_links]about_links.Link = undefined;
        // T1555: a Debug build may be told to build its links as a published
        // release would, so the `win-v` tag link is provable on the box. The
        // Version/Build rows above still name the build's own version.
        const link_version: []const u8 = if (open_url_seam.aboutVersion(arena)) |v| v else prov.version;
        const model = about_links.build(arena, link_version, prov.commit, &built) catch
            break :links &.{};
        var n: usize = 0;
        for (model) |m| {
            const label = std.unicode.utf8ToUtf16LeAlloc(arena, m.label) catch continue;
            link_store[n] = .{ .label = label, .url = m.url };
            n += 1;
        }
        break :links link_store[0..n];
    };

    // Stale: the box stops being an FYI and becomes the offer. Nothing about
    // "restart to pick it up" is discoverable otherwise, and this is the
    // surface the user opened precisely to ask the question.
    if (prov.newer_build_installed) {
        const r = ConfirmDialog.show(
            self.app,
            self.parent_window.hwnd,
            self.parent_window.scale,
            self.hwnd,
            .{
                .title = std.unicode.utf8ToUtf16LeStringLiteral("About Ghoztty"),
                .text = text_w,
                .style = .ok_cancel,
                .icon = .warning,
                .ok_label = std.unicode.utf8ToUtf16LeStringLiteral("Restart Now"),
                .cancel_label = std.unicode.utf8ToUtf16LeStringLiteral("Later"),
                .rows = rows,
                .links = links,
            },
        );
        log.info("about: newer build on disk, user chose {s}", .{if (r == .ok) "restart" else "later"});
        if (r == .ok) self.app.restartIntoInstalledBuild();
        return;
    }

    _ = ConfirmDialog.show(
        self.app,
        self.parent_window.hwnd,
        self.parent_window.scale,
        self.hwnd,
        .{
            .title = std.unicode.utf8ToUtf16LeStringLiteral("About Ghoztty"),
            .text = text_w,
            .style = .ok_only,
            .icon = .info,
            .rows = rows,
            .links = links,
        },
    );
}

/// The palette the command palette and the search bar paint from (T563).
///
/// They are panels — a surface floating over the terminal with text and rows
/// on it — and until T563 they were the last hardcoded-dark ones: `RGB(30,30,30)`
/// behind the palette, `RGB(60,60,80)` under its selected row, two greys for
/// its text. On a light theme that put a black popup over a white window, on
/// the surface a user opens most.
pub fn panelPalette(self: *const Surface) panel_theme.Panel {
    return system_colors.panelFor(self.app);
}

/// The palette popup's surface fill, keyed on its color so a theme flip
/// replaces the object rather than repainting through a stale one. Process
/// lifetime and GUI-thread only, like every other `CachedBrush` here.
var palette_bg_brush: brush_cache.CachedBrush = .{};

/// Drop every cached palette paint font, so the next paint makes them again
/// at the current scale (DPI change) or never (teardown).
fn freePalettePaintFonts(self: *Surface) void {
    inline for (.{ "palette_paint_font", "palette_emph_font", "palette_badge_font" }) |name| {
        if (@field(self, name)) |f| {
            _ = w32.DeleteObject(f);
            @field(self, name) = null;
        }
    }
}

/// A cached palette font from the design system's type ramp, made on first
/// use at the current scale.
fn paletteRampFont(slot: *?*anyopaque, font: type_ramp.Font) ?*anyopaque {
    if (slot.* == null) slot.* = rampFont(font);
    return slot.*;
}

/// A font for one role on the design system's type ramp (T2885). Every font
/// this file makes goes through here, so no surface can set a size the ramp
/// does not name; the caller owns the handle.
fn rampFont(font: type_ramp.Font) ?*anyopaque {
    return w32.CreateFontW(
        -font.height,
        0,
        0,
        0,
        font.weight,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        std.unicode.utf8ToUtf16LeStringLiteral(type_ramp.face),
    );
}

/// The command palette's query box (T2885): the Mac sets it at 20 pt light
/// (`CommandPalette.swift`, `.font(.system(size: 20, weight: .light))`), so it
/// is the ramp's subtitle size at a light weight rather than body - the one
/// input on Windows that is deliberately bigger than a dialog field, because
/// it is on the Mac.
fn paletteInputRamp(scale: f32) type_ramp.Font {
    return .{ .height = type_ramp.subtitle(scale).height, .weight = palette_input_weight };
}
const palette_input_weight: i32 = 300;

/// Whether a palette row is drawn set apart (T1754): only a registry command
/// can be, and only the one offering the update is.
fn paletteEntryEmphasis(idx: u16) bool {
    return idx < palette_entries.len and palette_entries[idx].emphasis;
}

/// The pill beside a palette row's title (T1754) — Mac's `CommandOption.badge`,
/// which is the pending version on the update row and nothing anywhere else.
fn paletteEntryBadge(self: *const Surface, idx: u16) ?[]const u8 {
    if (idx >= palette_entries.len) return null;
    if (palette_entries[idx].id != .install_update) return null;
    const pending = self.app.pendingUpdate() orelse return null;
    return if (pending.version.len == 0) null else pending.version;
}

/// Paint the command palette list area.
pub fn paintPalette(self: *Surface, hwnd: w32.HWND) void {
    var ps: w32.PAINTSTRUCT = undefined;
    const hdc = w32.BeginPaint(hwnd, &ps) orelse return;
    defer _ = w32.EndPaint(hwnd, &ps);
    self.paintPaletteInto(hdc, hwnd);
}

/// The same chrome into a caller's DC, so a pixel probe can photograph the
/// palette synchronously (T940's contract, extended to this popup by T563).
/// Without it `PrintWindow` with no flags draws nothing here and the palette
/// is the one surface in this task that cannot be measured at all.
pub fn paintPaletteInto(self: *Surface, hdc: w32.HDC, hwnd: w32.HWND) void {
    var client_rect: w32.RECT = undefined;
    if (w32.GetClientRect(hwnd, &client_rect) == 0) return;

    // The popup surface is the panel background. The brush is keyed on that
    // color rather than made once with the popup (T563): the popup outlives
    // its first open, so a brush created at construction time would still be
    // painting the palette the theme had then.
    const p = self.panelPalette();
    if (palette_bg_brush.get(system_colors.cr(p.bg))) |b| {
        _ = w32.FillRect(hdc, &client_rect, b);
    }

    // Reuse a cached body font; create on first paint and keep it for
    // the lifetime of this popup. Rebuilt by handleDpiChange.
    const s = self.scale;
    if (self.palette_paint_font == null) {
        self.palette_paint_font = rampFont(type_ramp.body(s));
    }
    const old_font = if (self.palette_paint_font) |f| w32.SelectObject(hdc, f) else null;
    defer {
        if (old_font) |of| _ = w32.SelectObject(hdc, of);
    }

    _ = w32.SetBkMode(hdc, 1); // TRANSPARENT

    const item_height: i32 = @intFromFloat(@round(PALETTE_ITEM_HEIGHT * s));
    const list_top: i32 = @intFromFloat(@round(PALETTE_LIST_TOP * s));
    const max_visible = palette_order.maxVisible(client_rect.bottom, list_top, item_height);
    if (max_visible <= 0) return; // popup too small to render any items

    // Scroll to keep the selection visible — the same derivation the click
    // hit-test maps back through (`paletteRowAtY`, T1671).
    const scroll_offset = palette_order.scrollOffset(self.palette_selected, max_visible);

    var i: u16 = 0;
    while (i < self.palette_count) : (i += 1) {
        const visual_idx = @as(i32, i) - scroll_offset;
        if (visual_idx < 0) continue;
        if (visual_idx >= max_visible) break;

        const y = list_top + visual_idx * item_height;
        const entry_idx = self.palette_filtered[i];

        // A section header (T891): the group's name in the dim secondary
        // color, never highlighted and never carrying a keybind hint —
        // Mac's uppercase caption above each section.
        if (paletteRowIsHeader(entry_idx)) {
            const label = if (entry_idx == PALETTE_HEADER_RECENT)
                palette_order.recent_header
            else
                palette_order.all_header;
            _ = w32.SetTextColor(hdc, system_colors.cr(p.secondary));
            var whdr_buf: [32]u16 = undefined;
            const whdr_len = std.unicode.utf8ToUtf16Le(&whdr_buf, label) catch 0;
            var hdr_rect = w32.RECT{
                .left = @intFromFloat(@round(12.0 * s)),
                .top = y + @as(i32, @intFromFloat(@round(6.0 * s))),
                .right = client_rect.right,
                .bottom = y + item_height,
            };
            _ = w32.DrawTextW(hdc, @ptrCast(&whdr_buf), @intCast(whdr_len), &hdr_rect, 0);
            continue;
        }

        const entry_name = self.paletteEntryName(entry_idx);
        const entry_action = self.paletteEntryAction(entry_idx);

        // Draw selection highlight
        if (i == self.palette_selected) {
            if (w32.CreateSolidBrush(system_colors.cr(p.select))) |sel_brush| {
                const sel_rect = w32.RECT{
                    .left = 0,
                    .top = y,
                    .right = client_rect.right,
                    .bottom = y + item_height,
                };
                _ = w32.FillRect(hdc, &sel_rect, sel_brush);
                _ = w32.DeleteObject(sel_brush);
            }
        }

        // The update row is set apart (T1754), Mac's `emphasis`: an accent
        // outline at 30% while it is not the selection, and a strong title.
        const emphasis = paletteEntryEmphasis(entry_idx);
        if (emphasis and i != self.palette_selected) {
            const inset: i32 = @intFromFloat(@round(4.0 * s));
            const radius: i32 = @intFromFloat(@round(5.0 * s));
            const pen = w32.CreatePen(w32.PS_SOLID, @max(1, @as(i32, @intFromFloat(@round(1.5 * s)))), system_colors.cr(color_math.mix(p.bg, p.accent, 0.3)));
            if (pen) |pn| {
                defer _ = w32.DeleteObject(pn);
                const old_brush = w32.SelectObject(hdc, w32.GetStockObject(w32.NULL_BRUSH));
                const old_pen = w32.SelectObject(hdc, pn);
                _ = w32.RoundRect(hdc, inset, y + 1, client_rect.right - inset, y + item_height - 1, radius * 2, radius * 2);
                _ = w32.SelectObject(hdc, old_pen);
                _ = w32.SelectObject(hdc, old_brush);
            }
        }
        if (emphasis) {
            if (paletteRampFont(&self.palette_emph_font, type_ramp.bodyStrong(s))) |f| _ = w32.SelectObject(hdc, f);
        }
        defer if (emphasis) {
            if (self.palette_paint_font) |f| _ = w32.SelectObject(hdc, f);
        };

        // Draw action name
        const text_pad: i32 = @intFromFloat(@round(12.0 * s));
        const text_top_pad: i32 = @intFromFloat(@round(4.0 * s));
        const kb_area: i32 = @intFromFloat(@round(160.0 * s));
        const row_text = if (i == self.palette_selected) p.text_on_select else p.text;
        const row_dim = if (i == self.palette_selected) p.secondary_on_select else p.secondary;
        const row_bg = if (i == self.palette_selected) p.select else p.bg;
        _ = w32.SetTextColor(hdc, system_colors.cr(row_text));
        var name_rect = w32.RECT{
            .left = text_pad,
            .top = y + text_top_pad,
            .right = client_rect.right - kb_area,
            .bottom = y + item_height,
        };
        var wname_buf: [128]u16 = undefined;
        // User-configured palette titles are arbitrary length; cap to the
        // buffer (N UTF-8 bytes ≤ N UTF-16 units) on a codepoint boundary so
        // a long title truncates instead of overflowing the stack buffer.
        const name_fit = palette_order.titlePrefix(entry_name, wname_buf.len);
        const wname_len = std.unicode.utf8ToUtf16Le(&wname_buf, name_fit) catch 0;
        _ = w32.DrawTextW(hdc, @ptrCast(&wname_buf), @intCast(wname_len), &name_rect, 0);

        // Dimmed trailing subtitle (T555): a jump entry's abbreviated cwd,
        // right-aligned in the space after the title — the same dim gray as
        // a keybind hint, and it cannot collide with one because jump
        // entries never carry a keybind. Right-aligned so a clip eats the
        // path's HEAD and the distinguishing tail survives.
        if (self.paletteEntrySubtitle(entry_idx)) |sub| {
            // Measure the painted title so the subtitle starts after it.
            var meas = name_rect;
            _ = w32.DrawTextW(
                hdc,
                @ptrCast(&wname_buf),
                @intCast(wname_len),
                &meas,
                0x0420, // DT_CALCRECT | DT_SINGLELINE
            );
            const gap: i32 = @intFromFloat(@round(12.0 * s));
            var sub_rect = w32.RECT{
                .left = meas.right + gap,
                .top = y + text_top_pad,
                .right = client_rect.right - text_pad,
                .bottom = y + item_height,
            };
            if (sub_rect.left < sub_rect.right) {
                _ = w32.SetTextColor(hdc, system_colors.cr(row_dim));
                var wsub_buf: [tab_tooltip.max_len]u16 = undefined;
                const wsub_len = std.unicode.utf8ToUtf16Le(&wsub_buf, sub) catch 0;
                _ = w32.DrawTextW(
                    hdc,
                    @ptrCast(&wsub_buf),
                    @intCast(wsub_len),
                    &sub_rect,
                    0x0022, // DT_RIGHT | DT_SINGLELINE
                );
                _ = w32.SetTextColor(hdc, system_colors.cr(row_text));
            }
        }

        // Draw keybinding hint on the right
        const trigger = if (entry_action) |a| menu_label.accelTrigger(&self.app.config.keybind.set, a) else null;
        if (trigger) |t| {
            _ = w32.SetTextColor(hdc, system_colors.cr(row_dim));
            var kb_buf: [64]u8 = undefined;
            const kb_len = formatTrigger(t, &kb_buf);
            var wkb_buf: [64]u16 = undefined;
            const wkb_len = std.unicode.utf8ToUtf16Le(&wkb_buf, kb_buf[0..kb_len]) catch 0;
            var kb_rect = w32.RECT{
                .left = client_rect.right - kb_area + text_top_pad,
                .top = y + text_top_pad,
                .right = client_rect.right - text_pad,
                .bottom = y + item_height,
            };
            _ = w32.DrawTextW(hdc, @ptrCast(&wkb_buf), @intCast(wkb_len), &kb_rect, 0x0002); // DT_RIGHT
        }

        // The version badge (T1754), Mac's accent capsule: accent text on a
        // 15% accent wash, caption-sized, at the row's trailing edge. It sits
        // in the keybind column, which a row carrying a badge never uses.
        if (self.paletteEntryBadge(entry_idx)) |badge| {
            const badge_font = paletteRampFont(&self.palette_badge_font, type_ramp.caption(s));
            const prev = if (badge_font) |f| w32.SelectObject(hdc, f) else null;
            defer if (prev) |pf| {
                _ = w32.SelectObject(hdc, pf);
            };
            var wbadge_buf: [32]u16 = undefined;
            const blen = @min(badge.len, wbadge_buf.len);
            const wbadge_len = std.unicode.utf8ToUtf16Le(&wbadge_buf, badge[0..blen]) catch 0;
            var meas = w32.RECT{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
            _ = w32.DrawTextW(hdc, @ptrCast(&wbadge_buf), @intCast(wbadge_len), &meas, 0x0420); // DT_CALCRECT | DT_SINGLELINE
            const pad_x: i32 = @intFromFloat(@round(7.0 * s));
            const pad_y: i32 = @intFromFloat(@round(3.0 * s));
            const pill_w = (meas.right - meas.left) + 2 * pad_x;
            const pill_h = (meas.bottom - meas.top) + 2 * pad_y;
            const pill = w32.RECT{
                .left = client_rect.right - text_pad - pill_w,
                .top = y + @divTrunc(item_height - pill_h, 2),
                .right = client_rect.right - text_pad,
                .bottom = y + @divTrunc(item_height - pill_h, 2) + pill_h,
            };
            const fill = system_colors.cr(color_math.mix(row_bg, p.accent, 0.15));
            if (w32.CreateSolidBrush(fill)) |br| {
                defer _ = w32.DeleteObject(br);
                const pen = w32.CreatePen(w32.PS_SOLID, 1, fill);
                if (pen) |pn| {
                    defer _ = w32.DeleteObject(pn);
                    const old_brush = w32.SelectObject(hdc, br);
                    const old_pen = w32.SelectObject(hdc, pn);
                    _ = w32.RoundRect(hdc, pill.left, pill.top, pill.right, pill.bottom, pill_h, pill_h);
                    _ = w32.SelectObject(hdc, old_pen);
                    _ = w32.SelectObject(hdc, old_brush);
                }
            }
            _ = w32.SetTextColor(hdc, system_colors.cr(p.accent));
            var text_rect = pill;
            _ = w32.DrawTextW(hdc, @ptrCast(&wbadge_buf), @intCast(wbadge_len), &text_rect, 0x0025); // DT_CENTER | DT_VCENTER | DT_SINGLELINE
        }
    }
}

/// Format a keybinding trigger for display (e.g. "Ctrl+Shift+T"). The
/// formatter is shared with the menu system (T190) so a chord reads the same
/// in the palette, the context menu, and the menu.
const formatTrigger = menu_label.formatTrigger;

/// Toggle window decorations (title bar + borders) on/off.
/// Delegates to the parent Window.
pub fn toggleWindowDecorations(self: *Surface) void {
    self.parent_window.toggleWindowDecorations();
}

/// Update the themed scrollbar to reflect the terminal's scroll state.
/// Called from performAction(.scrollbar) when the viewport changes.
pub fn setScrollbar(self: *Surface, scrollbar: terminal.Scrollbar) void {
    if (self.scrollbar) |sb| sb.update(scrollbar);
}

/// Scroll the terminal to the given absolute row offset.
/// Called by the themed scrollbar during drag / click.
pub fn scrollToOffset(self: *Surface, offset: usize) void {
    if (!self.core_surface_ready) return;
    _ = self.core_surface.performBindingAction(.{ .scroll_to_row = offset }) catch |err| {
        log.err("scrollToOffset error: {}", .{err});
    };
}

// -----------------------------------------------------------------------
// Message handlers called from App.surfaceWndProc
// -----------------------------------------------------------------------

/// Hold the terminal's grid at its size, or release it to the size its window
/// has now (T2459): a drag reshaping the row reflows each terminal once per
/// settle, not once per pointer step. Idempotent.
pub fn setResizeHold(self: *Surface, on: bool) void {
    if (self.resize_held == on or !self.core_surface_ready) return;
    self.resize_held = on;
    self.core_surface.holdResize(on);
}

/// Background over the parts of the client the last presented frame does not
/// cover (`resize_paint.uncoveredStrips`). Clips the scrollbar child, which
/// paints itself.
fn fillUncoveredStrips(self: *Surface, width: u32, height: u32) void {
    if (!self.has_presented_frame.load(.acquire)) return;
    // The frame covers the grid, which starts below the band (T2566).
    const band = self.gridBand();
    const r = resize_paint.uncoveredStrips(self.presented_size.load(.acquire), width, banner_layout.gridHeight(height, band));
    if (r.len == 0) return;
    const hwnd = self.hwnd orelse return;
    const dc = w32.GetDCEx(hwnd, null, w32.DCX_CACHE | w32.DCX_CLIPCHILDREN) orelse return;
    defer _ = w32.ReleaseDC(hwnd, dc);
    var paint: resize_paint.FillPaint = .solid;
    for (r.strips[0..r.len]) |s| {
        const rect: w32.RECT = .{
            .left = @intCast(s.left),
            .top = @as(i32, @intCast(s.top)) + @as(i32, @intCast(band)),
            .right = @intCast(s.right),
            .bottom = @as(i32, @intCast(s.bottom)) + @as(i32, @intCast(band)),
        };
        paint = self.paintBackgroundRect(dc, rect);
    }
    // Oracle for plain-child-strip-fill.ps1 (T2630): which panes got the
    // fill, and on which layer. The strips are sub-frame on screen, so the
    // decision is stated rather than photographed (the T1031 shape). `paint`
    // (T4366) says whether it was the glass sheet or a flat colour.
    log.debug("pane strip fill layered={} strips={d} comp={} paint={s}", .{ self.own_layer, r.len, self.spans_banner_band, @tagName(paint) });
}

/// Where a glass pane sits on its window's desk, for its background fills
/// (T4366): the slice its renderer was last handed, and the desk area's
/// origin in the top-level's client, which turns the child's position at
/// fill time back into desk coordinates.
pub const GlassFill = struct {
    spec: GlassBackdrop,
    area_origin: [2]i32,
};

/// Paint `rect` (pane-client pixels) with what this pane's renderer draws
/// behind its text (T4366): on glass, the sheet - `GLASS_TINT` of the pane's
/// background over its slice of the desk, the same pixels a glass viewer
/// paints (T1885) - else the pane's effective background, its tint included.
/// Both used to be the config background brush, a visible seam wherever the
/// fill showed beside the rendered card. Returns what it painted.
pub fn paintBackgroundRect(self: *Surface, dc: w32.HDC, rect: w32.RECT) resize_paint.FillPaint {
    const bg = self.effectiveBackground();
    if (resize_paint.fillPaint(self.glass_fill != null) == .sheet) {
        if (self.paintGlassRect(dc, rect, self.glass_fill.?, bg)) return .sheet;
    }
    const brush = fill_brush.get(w32.RGB(bg.r, bg.g, bg.b)) orelse self.app.bg_brush orelse return .solid;
    _ = w32.FillRect(dc, &rect, brush);
    return .solid;
}

var fill_brush: brush_cache.CachedBrush = .{};

/// The glass half of `paintBackgroundRect`. False when it could not (no
/// window, no memory, a child off its parent); the caller fills flat.
fn paintGlassRect(self: *Surface, dc: w32.HDC, rect: w32.RECT, g: GlassFill, bg: color_math.Rgb) bool {
    const rw = rect.right - rect.left;
    const rh = rect.bottom - rect.top;
    if (rw <= 0 or rh <= 0) return true;
    const hwnd = self.hwnd orelse return false;
    const parent = self.parent_window.hwnd orelse return false;
    // Where the child is NOW: a strip fill runs inside the batch that moved
    // it, before the desk paint that sends its renderer the new slice.
    var wr: w32.RECT = undefined;
    if (w32.GetWindowRect(hwnd, &wr) == 0) return false;
    var pt = w32.POINT{ .x = wr.left, .y = wr.top };
    if (w32.ScreenToClient(parent, &pt) == 0) return false;
    const at = resize_paint.deskPoint(.{ pt.x, pt.y }, g.area_origin, rect.left, rect.top);
    const n: usize = @intCast(rw * rh);
    if (self.fill_sheet_buf.len < n) {
        const next = std.heap.page_allocator.alloc(u32, n + n / 4) catch return false;
        if (self.fill_sheet_buf.len != 0) std.heap.page_allocator.free(self.fill_sheet_buf);
        self.fill_sheet_buf = next;
    }
    const px = self.fill_sheet_buf[0..n];
    // Out of the desk the window painted when it holds the region, else the
    // gradient evaluated - the viewer's order (T1923).
    const from_desk = if (self.parent_window.pane_desk.cached()) |d|
        sheet_workers.glassSheetFromDesk(px, @intCast(rw), @intCast(rh), at[0], at[1], d.pixels, @intCast(d.w), @intCast(d.h), bg, g.spec.sheet)
    else
        false;
    if (!from_desk) sheet_workers.glassSheetRegion(px, @intCast(rw), @intCast(rh), at[0], at[1], g.spec.full_w, g.spec.full_h, g.spec.palette, bg, g.spec.sheet);
    var bmi = std.mem.zeroes(w32.BITMAPINFO);
    bmi.bmiHeader.biSize = @sizeOf(w32.BITMAPINFOHEADER);
    bmi.bmiHeader.biWidth = rw;
    bmi.bmiHeader.biHeight = -rh; // top-down
    bmi.bmiHeader.biPlanes = 1;
    bmi.bmiHeader.biBitCount = 32;
    _ = w32.StretchDIBits(dc, rect.left, rect.top, rw, rh, 0, 0, rw, rh, px.ptr, &bmi, w32.DIB_RGB_COLORS, w32.SRCCOPY);
    return true;
}

/// Handle WM_SIZE.
pub fn handleResize(self: *Surface, width: u32, height: u32) void {
    // Skip zero-size events (minimized windows).
    if (width == 0 or height == 0) return;

    // T2609's floor arm (`GHOZTTY_RESIZE_NO_CONTENT=empty`): the pane's
    // resize is skipped altogether under an edge drag. The default held arm
    // (T2623) goes on below: the window's drag hold keeps the grid, and the
    // frame wait is skipped for a held grid.
    if (resize_content.action(contentMode(), self.in_live_resize) == .skip) {
        self.content_pending = .{ width, height };
        return;
    }

    // T2485 D18: the strips of a grown pane its last frame does not cover are
    // pure black on its own layer until the renderer presents at this size,
    // and the compositor shows them for a frame on every drag tick. Fill just
    // those, here, inside the batch's `EndDeferWindowPos`, so the frame that
    // shows the new rect shows background there instead. A cache DC: the
    // own DC belongs to the renderer thread's GL context.
    var cost_t: [3]i64 = .{ 0, 0, 0 };
    const cost_on = Window.batchCostOn();
    if (cost_on) _ = w32.QueryPerformanceCounter(&cost_t[0]);
    defer if (cost_on) {
        var t_end: i64 = 0;
        _ = w32.QueryPerformanceCounter(&t_end);
        Window.batch_cost.sizes +|= 1;
        Window.batch_cost.size_qpc += t_end - cost_t[0];
        Window.batch_cost.fill_qpc += cost_t[2] - cost_t[1];
    };
    // T2630: a plain child (`GHOZTTY_PANE_LAYER=0`) gets the same fill: its
    // grown strip shows the top-level's stale pixels instead of black. T2651:
    // so does a pane on the composition path - its swap chain is shown at the
    // presented size, and the columns a divider drag adds showed the old bar.
    if (resize_paint.fillsUncoveredStrips(.{
        .live = self.in_live_resize or self.parent_window.in_live_layout,
        .window_pixels_show = resize_paint.windowPixelsShow(self.parent_window.presenter != null, self.spans_banner_band),
        .translucent = self.parent_window.translucent or self.app.config.@"background-opacity" < 1.0,
        .keep_vacated = self.parent_window.keep_vacated_gutters,
    })) {
        if (cost_on) _ = w32.QueryPerformanceCounter(&cost_t[1]);
        self.fillUncoveredStrips(width, height);
        if (cost_on) _ = w32.QueryPerformanceCounter(&cost_t[2]);
    }

    Window.traceRenderStage("pane-size", self.hwnd);

    // D18b: inside a live batch the rest - grid reflow, renderer wake - waits
    // until every pane the batch moved has had that fill, so no pane's fill
    // queues behind another pane's resize work.
    if (self.parent_window.holdResize(self, width, height)) return;
    self.applyResize(width, height);
}

var content_mode_state: ?resize_content.Mode = null;

/// `GHOZTTY_RESIZE_NO_CONTENT` (T2609, `resize_content.zig`), read once.
pub fn contentMode() resize_content.Mode {
    if (content_mode_state) |m| return m;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, resize_content.env_name) catch null;
    defer if (raw) |r| std.heap.page_allocator.free(r);
    const m = resize_content.parse(raw);
    content_mode_state = m;
    return m;
}

/// The size loop ended (T2609): a size the content was kept from lands now.
pub fn endLiveResize(self: *Surface) void {
    self.in_live_resize = false;
    const p = self.content_pending orelse return;
    self.content_pending = null;
    self.handleResize(p[0], p[1]);
}

/// The resize work `handleResize` does at once, or that a live layout batch
/// runs for each pane once every pane has had its fill (D18b).
pub fn applyResize(self: *Surface, width: u32, client_height: u32) void {
    // T1343: one line of the drag measurement — how many panes a layout pass
    // actually resized, so "no frame waits" can be told apart from "no work".
    self.parent_window.noteResize();
    self.resizes +%= 1;

    // On the composition path the window spans the banner band and the grid
    // is what is left below it (T2566); everywhere else the band is 0.
    const band = self.gridBand();
    const height = banner_layout.gridHeight(client_height, band);
    self.height = height;
    // comp-present.ps1 section H's oracle: the grid a spanning window keeps.
    if (band > 0) log.debug("pane grid band={d} client={d}x{d} grid={d}", .{ band, width, client_height, height });

    // Pre-flight the scrollbar so we know whether to subtract its width.
    // This must happen before sizeCallback so the grid gets the right width.
    var grid_width = width;
    if (self.scrollbar) |sb| {
        const sub = sb.repositionAndResize();
        if (sub > 0 and grid_width > @as(u32, @intCast(sub))) {
            grid_width -= @as(u32, @intCast(sub));
        }
    }
    self.width = grid_width;

    // Reposition popups with corrected width.
    if (self.search_active) self.positionSearchBar();
    if (self.palette_active) self.positionCommandPalette();

    if (!self.core_surface_ready) return;

    // Notify the core surface so it recalculates the terminal grid,
    // updates the renderer viewport, and sends SIGWINCH to the PTY.
    // T1343: the pane's own share of a motion tick — grid reflow, renderer
    // viewport, PTY SIGWINCH — timed under GHOZTTY_PERF so the drag breakdown
    // names it instead of lumping it into "everything that is not the wait".
    var size_timer = if (self.parent_window.drag_perf_on)
        std.time.Timer.start() catch null
    else
        null;
    self.core_surface.sizeCallback(.{ .width = grid_width, .height = height }) catch |err| {
        log.err("sizeCallback error: {}", .{err});
        return;
    };
    // A pane opening out of its strip (T2458) is resized exactly once, while
    // hidden, and its card carries the first frame it draws at that size.
    // On the IO thread's debounce (100 ms while a program runs) that frame
    // still has the OLD grid in the new size, so the text re-wrapped only
    // after the glide landed (T4017). One resize, so no SIGWINCH storm to
    // spare it: reflow at once.
    if (self.flush_next_resize or (self.carried_hidden and !exactGridControl(self))) {
        self.flush_next_resize = false;
        self.core_surface.flushResize();
    }
    if (size_timer) |*t| self.parent_window.addResizeUs(t.read() / std.time.ns_per_us);
    // banner-row-align.ps1's oracle (T2707): where the grid's last row ends,
    // in this window's client px. The harness adds the window's screen top, so
    // a banner that moved the last row reads as a different number. The cell
    // size at the end is comp-glide-hold-onscreen.ps1's (T2776): the size a
    // block of N cells was DRAWN at, which a film that stretches every frame
    // by the same factor cannot vouch for on its own.
    {
        const sz = self.core_surface.size;
        const rows = sz.grid().rows;
        log.debug("pane grid last row hwnd={d} bottom={d} band={d} pad_top={d} rows={d} cell_h={d} cell_w={d}", .{
            if (self.hwnd) |h| @intFromPtr(h) else 0,
            band + sz.padding.top + @as(u32, rows) * sz.cell.height,
            band,
            sz.padding.top,
            rows,
            sz.cell.height,
            sz.cell.width,
        });
    }

    // During a resize the user is watching, block until the renderer has
    // presented one frame at the new size. This prevents the DWM from
    // stretching stale framebuffer content to fill the new window area, which
    // causes visible flicker.
    //
    // "Watching" is not the same as "dragging the border", which is what this
    // used to test (T1393): maximize, restore, Aero-snap and a title-bar
    // double-click resize the window with no modal size loop, so no
    // `WM_ENTERSIZEMOVE` arrives and `in_live_resize` stays false right
    // through a resize happening in front of the user. `resize_paint` owns the
    // rule now and is unit tested; the pass declaring itself live is what
    // covers the gestures with no loop to be inside of.
    const presented = self.has_presented_frame.load(.acquire);
    if (!presented) self.parent_window.noteFreshPane() else if (self.resize_held) self.parent_window.noteHeldPane();
    // T1476: the size this pane is now waiting to SEE. The renderer reads the
    // whole client rect (`OpenGL.surfaceSize`), not the grid width the
    // scrollbar carved out of it, so this is the raw WM_SIZE width over the
    // grid's height: the renderer subtracts the band too (T2566).
    self.awaited_size = 0;
    // T2666: inside a burst pre-layout this pane's frame at the new size is
    // drawn now but swapped with every other pane's at the end of
    // `WM_WINDOWPOSCHANGING`. Armed before the renderer is woken, and on both
    // branches below: since T2623 an edge drag holds the grid and takes the
    // asynchronous one, and the renderer still draws the held grid at the new
    // client size. The presenter path has no swap of its own to hold.
    if (self.present_link == null) _ = self.parent_window.burstHold(self, resize_paint.packSize(width, height));
    if (resize_paint.shouldPresentSynchronously(.{
        .in_live_resize = self.in_live_resize,
        .in_live_layout = self.parent_window.in_live_layout,
        .has_presented_frame = presented,
        .grid_held = self.resize_held,
        .carried_hidden = self.carried_hidden,
    })) {
        self.parent_window.notePresentSync();
        self.awaited_size = resize_paint.packSize(width, height);
        if (self.frame_event) |event| {
            // Reset the event before waking the renderer, so we
            // wait for a NEW frame, not a previously drawn one.
            _ = w32.ResetEvent(event);
        }

        // Wake the renderer to redraw at the new size. Forced (T1935): the
        // resize waits for this frame, so it must not be skipped as unchanged.
        self.core_surface.renderer_thread.force_frame.store(true, .release);
        self.core_surface.renderer_thread.wakeup.notify() catch {};

        if (self.frame_event) |_| {
            // T1343: hand the event to the layout pass, which waits for every
            // pane at once when it closes. Paid per pane this wait was the
            // whole reason a splitter drag got slower with each split — four
            // panes meant four 16 ms stalls for ONE mouse move. Only a resize
            // with no pass around it (or `GHOZTTY_DRAG_SERIAL_WAIT`, which
            // exists so the two shapes can be measured against each other)
            // falls through to waiting for itself.
            if (!self.parent_window.deferFrameWait(self)) {
                // T2621: on the presenter path the frame waited for is the
                // presenter's compose, so the presenter must first know where
                // this pane now is.
                if (self.present_link != null) self.parent_window.syncPresenter();
                var timer = if (self.parent_window.drag_perf_on)
                    std.time.Timer.start() catch null
                else
                    null;
                const outcome = self.waitForAwaitedFrame();
                self.parent_window.addFrameWait(
                    if (timer) |*t| t.read() / std.time.ns_per_us else 0,
                    outcome,
                );
            }
        }
    } else {
        // Outside live resize (programmatic resize, initial layout),
        // just wake the renderer asynchronously.
        // T2940: a hidden opening pane still names the size it must show at,
        // so its reveal can tell a frame that is behind (`awaitRevealFrame`).
        if (self.carried_hidden and presented) self.awaited_size = resize_paint.packSize(width, height);
        self.core_surface.renderer_thread.force_frame.store(true, .release);
        self.core_surface.renderer_thread.wakeup.notify() catch {};
    }
}

/// Adopt a new DPI: the core's font size, the popups' fonts and the
/// scrollbar. `dpi` is the value a top-level `WM_DPICHANGED` carried, which
/// the window forwards because this pane is a child and never hears it
/// (T1579); null re-reads it from the terminal window (a popup's own
/// `WM_DPICHANGED`, and a pane adopted into another window).
pub fn handleDpiChange(self: *Surface, dpi: ?u32) void {
    const old_scale = self.scale;
    if (dpi) |d| {
        self.scale = window_broadcast.scaleFromDpi(d);
    } else {
        self.updateDpiScale();
    }

    // The core sizes its font from the content scale, and nothing told it
    // the scale moved: `getContentScale` is only read at creation. So a
    // monitor move re-scaled the popups and left the grid's glyphs at the old
    // monitor's size (T1579). The core no-ops an unchanged DPI.
    if (self.scale != old_scale and self.core_surface_ready) {
        self.core_surface.contentScaleCallback(.{ .x = self.scale, .y = self.scale }) catch |err| {
            log.warn("content scale callback failed err={}", .{err});
        };
    }

    // Popup fonts were created at the previous DPI. Rebuild them at
    // the new scale so search-bar / palette text doesn't render
    // tiny/huge after dragging the window between monitors.
    const s = self.scale;
    if (self.search_font) |old| {
        _ = w32.DeleteObject(old);
        self.search_font = null;
    }
    if (self.palette_font) |old| {
        _ = w32.DeleteObject(old);
        self.palette_font = null;
    }
    if (self.link_font) |old| {
        // Rebuilt at the new scale by the next hover (setMouseOverLink).
        _ = w32.DeleteObject(old);
        self.link_font = null;
    }
    self.freePalettePaintFonts();
    if (self.search_edit) |edit| {
        self.search_font = rampFont(type_ramp.body(s));
        if (self.search_font) |f| {
            _ = w32.SendMessageW(edit, w32.WM_SETFONT, @intFromPtr(f), 1);
            // The count label shares the search font; re-send it too or the
            // label keeps a handle to the just-deleted HFONT.
            if (self.search_count_label) |label| {
                _ = w32.SendMessageW(label, w32.WM_SETFONT, @intFromPtr(f), 1);
            }
        }
    }
    if (self.palette_edit) |edit| {
        self.palette_font = rampFont(paletteInputRamp(s));
        if (self.palette_font) |f| {
            _ = w32.SendMessageW(edit, w32.WM_SETFONT, @intFromPtr(f), 1);
        }
    }

    // Notify the scrollbar of the new DPI.
    if (self.scrollbar) |sb| sb.onDpiChanged(@intFromFloat(self.scale * 96.0));
}

/// Re-read the scrollbar mode after a `WM_SETTINGCHANGE`, and re-flow the grid
/// if it moved. Reached from the top-level window's forward (T1579) and from a
/// popup's own copy of the broadcast; the second of the two is a no-op, since
/// the mode has already been adopted.
pub fn handleSettingsChange(self: *Surface) void {
    const sb = self.scrollbar orelse return;
    if (!sb.onSettingsChange()) return;
    // Re-flow the grid to accommodate a mode change, posted to the TERMINAL
    // window by name (T742): a broadcast reaches top-level windows, so the
    // window that heard it is never this one.
    if (self.hwnd) |surface_hwnd| {
        const width: u32 = self.width;
        const height: u32 = self.height;
        const lp_size: isize = @intCast((@as(usize, height) << 16) | @as(usize, width));
        _ = w32.PostMessageW(surface_hwnd, w32.WM_SIZE, 0, lp_size);
    }
}

/// Handle WM_KEYDOWN / WM_SYSKEYDOWN / WM_KEYUP / WM_SYSKEYUP.
pub fn handleKeyEvent(self: *Surface, wparam: usize, lparam: isize, action: input.Action) void {
    if (!self.core_surface_ready) return;
    const vk: u16 = @intCast(wparam & 0xFFFF);

    // The two synthetic keys the terminal must never be handed: VK_PROCESSKEY
    // (the IME owns the press and delivers its text through
    // WM_IME_COMPOSITION) and VK_PACKET (SendInput KEYEVENTF_UNICODE — screen
    // readers, on-screen keyboards, automation — whose character follows as its
    // own WM_CHAR, since App.run exempts the packet from the TranslateMessage
    // skip, T64). A packet additionally clears the produced-text flag: under
    // that skip an ordinary key never gets a WM_CHAR of its own, so the flag is
    // still stuck from the last text-producing keydown and would eat the
    // injected character. The rules and their reasons live in
    // `translate_policy.zig` alongside App.run's half, and are asserted there
    // (T222) — a real SendInput packet cannot be delivered off the input
    // desktop, so this branch has no automated path of its own.
    const disposition = translate_policy.keyDisposition(vk);
    if (disposition.clearsProducedText()) self.key_event_produced_text = false;
    if (disposition.dropsKey()) return;
    // Mac unsets the bell on any keyDown.
    if (action != .release) self.setBell(false);

    // F10 / a lone Alt press open the menu system (T190). Runs before the
    // key reaches the terminal so the disarm bookkeeping sees every key.
    if (self.trackMenuActivation(vk, lparam, action)) return;

    // ctrl+shift+n → "New Remote Window" (the machine chooser). Handled
    // locally (T22c decision 3): there is no core binding action for "new
    // remote window", so intercept the chord here, BEFORE keyCallback. On
    // Windows this shadows the cross-platform ctrl+shift+n → new_window
    // default (ctrl+n still opens a plain local window). First press only —
    // bit 30 of lparam is the previous key state, set on autorepeat.
    //
    // The chord itself is defined in `window_chord`, not here: a terminal pane
    // is only ONE of the things that can hold this window's keyboard, and when
    // it was spelled out inline a focused viewer pane opened a plain window
    // and a focused top-level window did nothing at all (T746).
    if (action == .press and (lparam & (1 << 30)) == 0) {
        if (window_chord.classify(vk, getModifiers(), self.parent_window.chordState())) |chord| switch (chord) {
            .new_remote_window => {
                log.info("machine chooser: opening via ctrl+shift+n", .{});
                self.parent_window.openMachineChooser();
                return;
            },
            .leave_rearrange_mode => {
                _ = self.parent_window.leaveRearrangeMode();
                return;
            },
        };
    }

    // Determine left/right for modifier keys using the extended key flag
    // (bit 24 of lparam) and specific left/right VK codes.
    const extended = (lparam & (1 << 24)) != 0;

    const key = mapVirtualKey(vk, extended);

    // Build modifier state
    const mods = getModifiers();

    // Win32 Input Mode (mode 9001): encode key events as
    // \x1b[Vk;Sc;Uc;Kd;Cs;Rc_ sequences that ConPTY reconstructs
    // into INPUT_RECORD structs. This provides full Unicode support
    // and bypasses ConPTY codepage issues.
    //
    // We still need to check keybindings first (e.g., Ctrl+Shift+C
    // for copy) so they work in this mode. Only fall through to
    // Win32 input encoding if no binding matched.
    // ONE priority lock per key event (T3066): the mode and the encoder
    // options are read together here and handed on, so neither the core's
    // encodeKey nor the kitty bridge re-takes the mutex for the same event.
    const key_modes = self.keyModeSnapshot();
    if (key_modes.win32_input) {
        // Check keybindings for non-modifier keys (Ctrl+Shift+C, etc.).
        // Modifier-only keys never have bindings, and sending them
        // through keyCallback would clear the selection.
        if (!key.modifier()) {
            const actual_action_w32 = if (action == .press and (lparam & (1 << 30)) != 0)
                input.Action.repeat
            else
                action;
            const unshifted_cp: u21 = if (key.codepoint()) |cp| cp else 0;
            const effect = self.core_surface.keyCallbackOpts(.{
                .action = actual_action_w32,
                .key = key,
                .mods = mods,
                .consumed_mods = .{},
                .utf8 = "", // no text — let Win32 input handle it
                .unshifted_codepoint = unshifted_cp,
            }, .{ .win32_input = true }) catch |err| {
                log.err("key callback error: {}", .{err});
                return;
            };
            // If a keybinding consumed the event, don't send Win32 input.
            if (effect == .consumed or effect == .closed) return;

            // A modified Enter/Tab/Backspace/Escape the program asked to
            // receive in kitty or modifyOtherKeys form cannot survive as a
            // key record: conhost flattens Ctrl+Enter to LF (T2693).
            if (self.sendKittyBridgedKey(key_modes.encode, key, mods, actual_action_w32)) return;
        }

        // No binding matched — send as Win32 input sequence.
        self.sendWin32InputEvent(vk, lparam, action);
        return;
    }

    // Check if the key is a repeat (bit 30 of lparam is set for KEYDOWN
    // if the key was already down).
    const actual_action = if (action == .press and (lparam & (1 << 30)) != 0)
        input.Action.repeat
    else
        action;

    // Try to get the unshifted codepoint for this key
    const unshifted_codepoint: u21 = if (key.codepoint()) |cp| cp else 0;

    // Use ToUnicode to translate the key press into UTF-16 text,
    // then convert to UTF-8 for the key event. Only for press/repeat.
    var utf8_buf: [16]u8 = undefined;
    var utf8_text: []const u8 = "";
    var consumed_mods: input.Mods = .{};
    // The modifier set actually encoded into the key event. AltGr handling
    // below may clear ctrl+alt on this copy without disturbing `mods`.
    var event_mods = mods;

    // Reset the flag — WM_CHAR should be allowed through unless
    // ToUnicode produces text below.
    self.key_event_produced_text = false;

    if ((actual_action == .press or actual_action == .repeat) and !isModifierVk(vk)) {
        // App.run skips TranslateMessage for surface keyboard messages, so
        // this ToUnicode call owns the per-queue dead-key state. result>0
        // means composed text (including composition with a previously
        // pending dead key); result<0 means VK is itself a dead key and
        // ToUnicode just stored it for the next call.
        var keyboard_state: [256]u8 = undefined;
        if (w32.GetKeyboardState(&keyboard_state) != 0) {
            // Mask to 8 bits — bit 24 of lparam is the extended-key flag,
            // not part of the scancode. Including it broke ToUnicode for
            // AltGr layouts (German, Polish) and arrow/numpad keys.
            const scancode: u32 = @intCast((lparam >> 16) & 0xFF);
            var utf16_buf: [4]u16 = undefined;
            const result = w32.ToUnicode(
                @intCast(vk),
                scancode,
                &keyboard_state,
                &utf16_buf,
                utf16_buf.len,
                0,
            );
            if (result > 0) {
                const utf16_slice = utf16_buf[0..@intCast(result)];
                // Skip Ctrl-induced control chars (0x01-0x1A): the core
                // handles modifier combos via key + mods, and emitting
                // the control char here would double-encode.
                if (utf16_slice[0] >= 0x20) {
                    // 4 units into 16 bytes is measured; the bounded call
                    // (T990) keeps it measured for whoever edits either.
                    const len = utf16_text.toUtf8Truncating(&utf8_buf, utf16_slice);
                    if (len > 0) {
                        utf8_text = utf8_buf[0..len];
                        if (mods.shift) consumed_mods.shift = true;
                        self.key_event_produced_text = true;
                        // AltGr layouts: Windows reports AltGr as
                        // Left-Ctrl+Right-Alt. When that combination itself
                        // produced printable text (e.g. German AltGr+Q '@',
                        // AltGr+8 '['), strip ctrl+alt from the ENCODED mods.
                        // The core key encoder reads raw event.mods and would
                        // otherwise turn the literal into a C0/CSIu control
                        // sequence. Gate on the right-Alt physically being down
                        // so genuine Ctrl+Alt chords are left untouched.
                        if (mods.ctrl and mods.alt and
                            (keyboard_state[w32.VK_RMENU] & 0x80) != 0)
                        {
                            event_mods.ctrl = false;
                            event_mods.alt = false;
                            consumed_mods.ctrl = true;
                            consumed_mods.alt = true;
                        }
                    }
                }
            }
        }
    }

    const event = input.KeyEvent{
        .action = actual_action,
        .key = key,
        .mods = event_mods,
        .consumed_mods = consumed_mods,
        .utf8 = utf8_text,
        .unshifted_codepoint = unshifted_codepoint,
    };

    _ = self.core_surface.keyCallback(event) catch |err| {
        log.err("key callback error: {}", .{err});
    };
}

/// Handle WM_CHAR — character input after translation.
/// Win32 delivers codepoints > U+FFFF as two WM_CHAR messages
/// containing a UTF-16 surrogate pair (high then low).
///
/// Text is routed through keyCallback (not textCallback!) with
/// key=.unidentified, mirroring how GTK handles IME commits.
/// textCallback is for clipboard paste; keyCallback is for keyboard/IME text.
pub fn handleCharEvent(self: *Surface, wparam: usize) void {
    if (!self.core_surface_ready) return;
    const char_code: u16 = @intCast(wparam & 0xFFFF);

    // Skip control characters that are handled via WM_KEYDOWN
    if (char_code < 0x20 and char_code != '\t' and char_code != '\r' and char_code != '\n') return;

    // Handle UTF-16 surrogate pairs for codepoints > U+FFFF (e.g. emoji).
    const codepoint: u21 = if (char_code >= 0xD800 and char_code <= 0xDBFF) {
        // High surrogate — buffer it and wait for the low surrogate.
        self.high_surrogate = char_code;
        return;
    } else if (char_code >= 0xDC00 and char_code <= 0xDFFF) blk: {
        // Low surrogate — combine with buffered high surrogate.
        if (self.high_surrogate != 0) {
            const hi: u21 = self.high_surrogate;
            self.high_surrogate = 0;
            break :blk @intCast((@as(u21, hi - 0xD800) << 10) + (@as(u21, char_code) - 0xDC00) + 0x10000);
        }
        // Low surrogate without preceding high — invalid, skip.
        return;
    } else blk: {
        self.high_surrogate = 0; // Reset any stale high surrogate.
        break :blk @intCast(char_code);
    };

    // Convert codepoint to UTF-8
    var utf8_buf: [4]u8 = undefined;
    const len = std.unicode.utf8Encode(codepoint, &utf8_buf) catch return;

    // Send through keyCallback with .unidentified key — this is the
    // standard path for IME/text input (same as GTK's imCommit).
    // keyCallback will encode the utf8 text and write it to the PTY.
    _ = self.core_surface.keyCallback(.{
        .action = .press,
        .key = .unidentified,
        .mods = .{},
        .consumed_mods = .{},
        .composing = false,
        .utf8 = utf8_buf[0..len],
    }) catch |err| {
        log.err("text input callback error: {}", .{err});
    };
}

/// Remember the client-coordinate cursor position a mouse message carried,
/// so `getCursorPos` has an answer when `GetCursorPos` cannot give one.
/// Mouse-message lparams are SIGNED 16-bit halves: a drag past the left or
/// top edge (with capture held) legitimately reports negative coordinates,
/// so they must be sign-extended, not masked.
pub fn noteCursorFromLparam(self: *Surface, lparam: isize) void {
    self.last_cursor_client = cursorFromLparam(lparam);
}

pub fn cursorFromLparam(lparam: isize) w32.POINT {
    return .{
        .x = @as(i16, @truncate(@as(isize, lparam & 0xFFFF))),
        .y = @as(i16, @truncate(@as(isize, (lparam >> 16) & 0xFFFF))),
    };
}

/// Whether a mouse message's point is NEWS to the core (T802).
///
/// `null` — nothing delivered yet this surface — is news, so the very first
/// message always positions the core. An identical point is not: forwarding
/// it again with a button held reads as a zero-distance drag.
pub fn cursorMoved(last: ?w32.POINT, now: w32.POINT) bool {
    const prev = last orelse return true;
    return prev.x != now.x or prev.y != now.y;
}

test "cursorMoved only reports a point the core has not seen" {
    const testing = std.testing;
    const p: w32.POINT = .{ .x = 120, .y = 48 };

    // First message on this surface: nothing to compare against, so deliver.
    try testing.expect(cursorMoved(null, p));

    // The button-up of a double-click carries the press's own point. This is
    // the T802 case: delivering it again is a zero-distance drag that
    // replaces the link the double-click selected with the bare word.
    try testing.expect(!cursorMoved(p, p));

    // Real travel in either axis is still delivered, including the negative
    // coordinates a capture-held drag past the top-left produces.
    try testing.expect(cursorMoved(p, .{ .x = 121, .y = 48 }));
    try testing.expect(cursorMoved(p, .{ .x = 120, .y = 49 }));
    try testing.expect(cursorMoved(p, .{ .x = -5, .y = -10 }));
}

test "viewer_accel.keyFromVk never drifts from mapVirtualKey" {
    // `viewer_accel.zig` cannot import an OS surface, so its VK table is
    // literals. This lane CAN name the `w32.VK_*` constants through
    // `mapVirtualKey`, so the whole 8-bit VK space is the drift guard: a
    // transcription error over there fails here, on the box, every run.
    const viewer_accel = @import("viewer_accel.zig");
    for (0..256) |vk_usize| {
        const vk: u16 = @intCast(vk_usize);
        try std.testing.expectEqual(mapVirtualKey(vk, false), viewer_accel.keyFromVk(vk, false));
        try std.testing.expectEqual(mapVirtualKey(vk, true), viewer_accel.keyFromVk(vk, true));
    }
}

test "cursorFromLparam decodes signed 16-bit halves" {
    const testing = std.testing;
    // Ordinary in-window point.
    var p = cursorFromLparam(@as(isize, (40 << 16) | 10));
    try testing.expectEqual(@as(i32, 10), p.x);
    try testing.expectEqual(@as(i32, 40), p.y);

    // Dragging past the top-left with capture held: both halves are
    // negative, and masking instead of sign-extending would read them as
    // ~65500 and send the selection off to the far corner.
    p = cursorFromLparam(@as(isize, @bitCast(@as(usize, 0xFFF6_FFFB))));
    try testing.expectEqual(@as(i32, -5), p.x);
    try testing.expectEqual(@as(i32, -10), p.y);

    // Right/bottom edge of a wide window stays positive.
    p = cursorFromLparam(@as(isize, (0x7FFF << 16) | 0x7FFF));
    try testing.expectEqual(@as(i32, 32767), p.x);
    try testing.expectEqual(@as(i32, 32767), p.y);
}

/// Handle WM_LBUTTONDOWN / WM_RBUTTONDOWN / WM_MBUTTONDOWN /
/// WM_LBUTTONUP / WM_RBUTTONUP / WM_MBUTTONUP. `wparam` is the mouse
/// message's MK_* modifier word: shift/ctrl come from it (queue-synchronized
/// with the click, and honored for posted/synthetic messages that GetKeyState
/// can never see) while alt/super still come from getModifiers().
pub fn handleMouseButton(
    self: *Surface,
    button: input.MouseButton,
    action: input.MouseButtonState,
    wparam: usize,
    lparam: isize,
) void {
    if (!self.core_surface_ready) return;
    const point = cursorFromLparam(lparam);
    const x: f32 = @floatFromInt(point.x);
    const y: f32 = @floatFromInt(banner_layout.gridY(point.y, self.gridBand()));
    const pos: apprt.CursorPos = .{ .x = x, .y = y };
    const prev_cursor_client = self.last_cursor_client;
    self.last_cursor_client = point;
    var mods = getModifiers();
    mods.shift = (wparam & w32.MK_SHIFT) != 0;
    mods.ctrl = (wparam & w32.MK_CONTROL) != 0;
    if (button == .right and action == .press and terminal_link.webMenu(self, mods, pos, point)) return;
    if (button == .right and action == .release and self.mouse_button_mask & 2 == 0) return;

    // Capture mouse on the first pressed button; release only when all
    // buttons are up. Otherwise a right-click in the middle of a left-
    // button drag clobbers capture, and the next up-event releases it
    // for everyone.
    const bit: u3 = switch (button) {
        .left => 1,
        .right => 2,
        .middle => 4,
        else => 0,
    };
    if (bit != 0) {
        const prev = self.mouse_button_mask;
        if (action == .press) {
            self.mouse_button_mask |= bit;
            if (prev == 0) {
                if (self.hwnd) |hwnd| _ = w32.SetCapture(hwnd);
            }
        } else {
            self.mouse_button_mask &= ~bit;
            if (prev != 0 and self.mouse_button_mask == 0) {
                _ = w32.ReleaseCapture();
            }
        }
    }

    // T240: a right-press that mouse reporting would swallow opens the
    // context menu instead of reaching the terminal application. Every pane
    // the user keeps open is a TUI (Claude Code, vim, lazygit) and they all
    // turn reporting on, so the old `!consumed` gate below made the menu
    // unreachable in practice — the feature read as missing because it was.
    //
    // The decision has to happen BEFORE the core sees the press: once
    // reported, the click is gone to the app and the selection the menu
    // would act on has been cleared. Nothing is synthesized to the core
    // here either — it never saw the press, so there is no click state to
    // unstick, and a lone synthesized release would be REPORTED to the app
    // as a release with no press.
    if (button == .right and
        action == .press and
        self.core_surface.rightPressWouldReport(mods))
    {
        self.showContextMenuUnreported(lparam);
        return;
    }

    // Update cursor position first — but only when this message actually
    // carries a NEW point (T802).
    //
    // Every Windows mouse message carries a client point, and forwarding it
    // ahead of the button is what makes a press land on the right cell when
    // no WM_MOUSEMOVE preceded it (posted input, a pane appearing under a
    // stationary cursor). Re-sending a point the core already has is not
    // free: with a button down the core reads a position update as a DRAG,
    // so the button-up that ends a double-click used to arrive as a
    // zero-distance word-drag and replaced the link the double-click had
    // selected with the bare word under the pointer. macOS never had this —
    // its mouseUp sends no position at all.
    //
    // The core is guarded too (`samePin` in `Surface.zig`); this half keeps
    // the redundant event from being manufactured in the first place.
    if (cursorMoved(prev_cursor_client, point)) {
        self.core_surface.cursorPosCallback(pos, mods) catch |err| {
            log.err("cursor pos callback error: {}", .{err});
        };
    }
    // comp-present.ps1 section I's oracle (T2567): the cell a press or a
    // release reaches, so a banded window can be held to the moved one's.
    if (comptime std.log.logEnabled(.debug, .win32)) {
        const cell = self.core_surface.posToViewport(x, y);
        log.debug("pane mouse {s} {s} cell={d},{d} band={d}", .{ @tagName(button), @tagName(action), cell.x, cell.y, self.gridBand() });
    }

    const consumed = terminal_link.dispatchButton(self, pos, action, button, mods) catch |err| blk: {
        log.err("mouse button callback error: {}", .{err});
        break :blk true;
    };

    // Unconsumed right-press under the default right-click-action =
    // context-menu: the core has already selected the hovered word/link
    // and returned false, signalling the apprt to show its context menu
    // (same contract the GTK apprt follows).
    if (!consumed and button == .right and action == .press) {
        self.showContextMenu(lparam);
    }
}

/// Show the context menu for a right-press the core never saw (T240: the
/// mouse-reporting bypass). Same capture cleanup as `showContextMenu`, minus
/// the synthesized release — there is no press to balance, and the release
/// would be reported to the application as an orphan.
fn showContextMenuUnreported(self: *Surface, lparam: isize) void {
    self.releaseMouseForMenu();
    self.openContextMenu(
        @intCast(@as(i16, @truncate(@as(isize, lparam & 0xFFFF)))),
        @intCast(@as(i16, @truncate(@as(isize, (lparam >> 16) & 0xFFFF)))),
    );
}

/// The press handler took mouse capture; release it and clear the mask
/// before the modal menu loop, otherwise the pending button-up is captured
/// and immediately dismisses the menu.
fn releaseMouseForMenu(self: *Surface) void {
    if (self.mouse_button_mask != 0) {
        self.mouse_button_mask = 0;
        _ = w32.ReleaseCapture();
    }
}

/// Show the surface right-click context menu at the given client coords
/// (packed in lparam like a mouse message). Press-path entry: cleans up
/// mouse capture and synthesizes the right-button release before the modal
/// menu loop.
fn showContextMenu(self: *Surface, lparam: isize) void {
    self.releaseMouseForMenu();

    // TrackPopupMenuEx's modal loop takes capture and swallows the physical
    // WM_RBUTTONUP, so the core would never see the right-button release and
    // would leave click_state[right] stuck at .press (corrupting later mouse
    // motion). Synthesize the release now.
    _ = self.core_surface.mouseButtonCallback(.release, .right, getModifiers()) catch |err| {
        log.err("mouse button callback error: {}", .{err});
    };

    self.openContextMenu(
        @intCast(@as(i16, @truncate(@as(isize, lparam & 0xFFFF)))),
        @intCast(@as(i16, @truncate(@as(isize, (lparam >> 16) & 0xFFFF)))),
    );
}

/// Classic Windows menu activation for the menu system (T190): **F10** and
/// a **lone Alt press** open the menu at the tab strip's ≡ button. Windows
/// users still reach for both, and neither had any meaning here before.
///
/// Returns true when the key was consumed (F10 only).
///
/// Two deliberate narrowings, because this is a terminal and the child owns
/// the keyboard:
///
///   - **Alt only counts when it is alone.** It arms on a first press with
///     no other modifier held and disarms on any other key, on autorepeat,
///     and on focus loss (alt+tab) — so alt-as-a-modifier, alt+key escape
///     sequences and alt+tab are all untouched. The release is never
///     consumed, so a client reading key releases still sees it.
///   - **F10 yields to full-screen TUIs.** `htop`, `mc` and friends bind F10
///     and they all run on the ALTERNATE screen; a shell prompt does not.
///     So F10 opens the menu on the primary screen only, and is passed
///     through untouched on the alternate one. That is a measurable
///     discriminator rather than a guess about what the child wants.
///   - **F10 yields to a user binding** (T575). A `keybind = f10=…`, a key
///     table whose trigger is F10, or the second half of a sequence all beat
///     the menu: the user stated an intent and the platform default is only a
///     default. Alt is untouched by that rule — see `menu_activation.zig`,
///     which holds the F10 predicate and its tests.
///
/// The menu itself is opened by POSTING to the window (WM_APP_OPEN_MENU),
/// never by tracking a modal popup nested inside this key WndProc.
fn trackMenuActivation(
    self: *Surface,
    vk: u16,
    lparam: isize,
    action: input.Action,
) bool {
    const repeat = (lparam & (1 << 30)) != 0;

    if (vk == w32.VK_MENU) {
        if (action == .press) {
            // Autorepeat means the key is being HELD as a modifier.
            if (repeat) {
                self.alt_menu_armed = false;
                return false;
            }
            const ctrl = w32.GetKeyState(@as(i32, w32.VK_CONTROL)) < 0;
            const shift = w32.GetKeyState(@as(i32, w32.VK_SHIFT)) < 0;
            const winkey = w32.GetKeyState(@as(i32, w32.VK_LWIN)) < 0 or
                w32.GetKeyState(@as(i32, w32.VK_RWIN)) < 0;
            self.alt_menu_armed = !ctrl and !shift and !winkey;
            return false;
        }

        // Release: open the menu if nothing intervened, and still deliver
        // the release to the terminal.
        if (self.alt_menu_armed) {
            self.alt_menu_armed = false;
            self.postOpenMenu();
        }
        return false;
    }

    // Any other key ends the "lone" part of a lone Alt.
    self.alt_menu_armed = false;

    if (action != .press or vk != w32.VK_F10) return false;

    const mods = getModifiers();

    // The alternate-screen probe takes the renderer lock and the binding
    // lookup walks the keybind state, so ask the cheap questions first: a
    // modified or repeating F10 is not a menu request and needs neither.
    if (!menu_activation.f10OpensMenu(.{ .mods = mods, .repeat = repeat })) return false;

    if (!menu_activation.f10OpensMenu(.{
        .mods = mods,
        .repeat = repeat,
        .on_alternate_screen = self.onAlternateScreen(),
        // A user binding on F10 wins over the menu (T575). `keyEventIsBinding`
        // is the same lookup `keyCallback` is about to do — the in-flight
        // sequence first, then the active key tables inner-to-outer, then the
        // root set — so an F10 that is the second half of a chord, or a table's
        // trigger, keeps the menu shut exactly as a root binding does.
        .has_binding = self.core_surface.keyEventIsBinding(.{
            .action = .press,
            .key = .f10,
            .mods = mods,
            .consumed_mods = .{},
            .utf8 = "",
            .unshifted_codepoint = 0,
        }) != null,
    })) return false;

    self.postOpenMenu();
    return true;
}

/// Is the terminal showing the alternate screen (i.e. a full-screen TUI is
/// running)?
///
/// PRIORITY (T114), for the same reason `isWin32InputMode` is: this runs on
/// the GUI thread on an F10 keystroke, and the plain mutex can be held by a
/// busy pane's IO/renderer for seconds. Measured with the plain lock: F10
/// right after a zoom, or while a child was flooding output, produced NO
/// menu within 3s and then opened one several seconds later, out of band.
fn onAlternateScreen(self: *Surface) bool {
    if (!self.core_surface_ready) return false;
    self.core_surface.renderer_state.lockPriority();
    defer self.core_surface.renderer_state.unlockPriority();
    return self.core_surface.io.terminal.screens.active_key == .alternate;
}

/// Ask the parent window to open the menu system from its message loop.
fn postOpenMenu(self: *Surface) void {
    const hwnd = self.parent_window.hwnd orelse return;
    _ = w32.PostMessageW(hwnd, Window.WM_APP_OPEN_MENU, 0, 0);
}

/// Keyboard-invoked context menu (WM_CONTEXTMENU: VK_APPS / Shift+F10
/// falling through to DefWindowProc, or automation). Opens at the pane
/// center — there is no click point.
pub fn showContextMenuKeyboard(self: *Surface) void {
    const hwnd = self.hwnd orelse return;
    var rc: w32.RECT = undefined;
    if (w32.GetClientRect(hwnd, &rc) == 0) return;
    // The centre of the grid, which starts below the banner band a spanning
    // window carries (T2567).
    const band = self.gridBand();
    const grid_h = banner_layout.gridHeight(@intCast(@max(rc.bottom - rc.top, 0)), band);
    const cx = @divTrunc(rc.right - rc.left, 2);
    const cy = banner_layout.clientY(@intCast(grid_h / 2), band);
    // comp-present.ps1 section I's oracle (T2567).
    log.debug("pane keyboard menu client={d},{d} band={d}", .{ cx, cy, band });
    self.openContextMenu(cx, cy);
}

/// Build + track the context menu at the given client point and dispatch
/// the chosen command. Items and flags come from the pure context_menu
/// model (Mac surface-menu parity, T102); dispatch goes through the same
/// binding actions as the command palette.
fn openContextMenu(self: *Surface, client_x: i32, client_y: i32) void {
    const hwnd = self.hwnd orelse return;

    const menu = w32.CreatePopupMenu() orelse return;
    defer _ = w32.DestroyMenu(menu);

    // Restart Pane with Shell (T3752): a submenu of the installed shells,
    // after Terminal Read-only. Its command ids sit above every top-level id
    // (`restart_shell.submenu_base`). Not offered for a pane on another
    // machine, whose shells are not this machine's list.
    var shells_arena = std.heap.ArenaAllocator.init(self.app.core_app.alloc);
    defer shells_arena.deinit();
    const shells: []const pane_restart.Choice = if (self.pane_view) |pv|
        (if (pane_restart.offered(pv)) pane_restart.installedChoices(shells_arena.allocator()) catch &.{} else &.{})
    else
        &.{};

    const items = context_menu.build(.{
        .has_selection = self.core_surface.hasSelection(),
        .readonly = self.core_surface.readonly,
    });
    for (items) |item| switch (item) {
        .separator => _ = w32.AppendMenuW(menu, w32.MF_SEPARATOR, 0, null),
        .cmd => |c| {
            defer if (c.id == context_menu.restart_shell_after and shells.len > 0)
                self.appendRestartShellMenu(menu, shells);
            var flags: u32 = w32.MF_STRING;
            if (!c.enabled) flags |= w32.MF_GRAYED;
            if (c.checked) flags |= w32.MF_CHECKED;
            // AppendMenuW copies the string, so a per-item stack buffer is
            // enough to carry the accelerator label.
            var label: menu_label.Buf = undefined;
            _ = w32.AppendMenuW(
                menu,
                flags,
                @intFromEnum(c.id),
                self.menuLabel(c.id, c.title, &label),
            );
        },
    };

    var pt = w32.POINT{ .x = client_x, .y = client_y };
    _ = w32.ClientToScreen(hwnd, &pt);

    const cmd = w32.TrackPopupMenuEx(
        menu,
        w32.TPM_LEFTALIGN | w32.TPM_TOPALIGN | w32.TPM_RETURNCMD,
        pt.x,
        pt.y,
        hwnd,
        null,
    );

    if (restart_shell.submenuIndex(@intCast(cmd), shells.len)) |i| {
        // Deferred to the top of the loop: this surface is the one being
        // replaced, and we are inside its window procedure.
        pane_restart.request(self.app, self.paneId(), shells[i].spec);
        return;
    }

    const id = std.meta.intToEnum(
        context_menu.Id,
        @as(usize, @intCast(cmd)),
    ) catch return; // 0 = dismissed without choosing
    if (id == .bg_color) {
        self.pickBackgroundColor();
        return;
    }
    // Everything else is a binding action, and it is the SAME action the
    // item's accelerator hint was formatted from (context_menu.action).
    const binding = context_menu.action(id) orelse return;
    _ = self.core_surface.performBindingAction(binding) catch |err| {
        log.err("context menu action failed err={}", .{err});
    };
}

/// The "Restart Pane with Shell" submenu (T3752), one item per shell.
fn appendRestartShellMenu(self: *Surface, menu: w32.HMENU, shells: []const pane_restart.Choice) void {
    _ = self;
    const sub = w32.CreatePopupMenu() orelse return;
    for (shells, 0..) |c, i| {
        var wide: [128:0]u16 = undefined;
        const n = std.unicode.utf8ToUtf16Le(wide[0 .. wide.len - 1], c.label) catch continue;
        wide[n] = 0;
        _ = w32.AppendMenuW(sub, w32.MF_STRING, restart_shell.submenu_base + i, wide[0..n :0]);
    }
    // MF_POPUP hands `sub` to `menu`, which destroys it with itself.
    _ = w32.AppendMenuW(
        menu,
        w32.MF_POPUP,
        @intFromPtr(sub),
        std.unicode.utf8ToUtf16LeStringLiteral(restart_shell.title),
    );
}

/// Menu item text for `id`: the base title, plus a tab and the accelerator
/// when the live keybind set has a trigger for the item's action — the
/// Windows convention, and the app's only self-teaching surface for chords
/// (T129: the pane banner's ctrl+shift+b differs from the Mac cmd+r and was
/// named nowhere, so users concluded the feature was broken). Reading the
/// trigger from config means a rebind relabels the menu, and an unbound
/// action simply shows no hint.
///
/// Returns a pointer into `buf`, or `title` itself when there is no chord.
/// The formatting itself is `menu_label.withAccel`, shared with the menu
/// system (T190) so the two menu surfaces cannot label the same chord
/// differently.
fn menuLabel(
    self: *const Surface,
    id: context_menu.Id,
    title: [:0]const u16,
    buf: *menu_label.Buf,
) [*:0]const u16 {
    const act = context_menu.action(id) orelse return title.ptr;
    return menu_label.withAccel(
        title,
        menu_label.accelTrigger(&self.app.config.keybind.set, act),
        buf,
    );
}

/// The pane's effective background: the explicit/inherited tint when set,
/// otherwise the configured terminal background (the Mac's
/// `backgroundTintNSColor ?? derivedConfig.backgroundColor`).
pub fn effectiveBackground(self: *Surface) color_math.Rgb {
    if (self.background_tint) |tint| return tint;
    const bg = self.app.config.background.toTerminalRGB();
    return .{ .r = bg.r, .g = bg.g, .b = bg.b };
}

/// Apply a background tint to the live terminal (T67). Always sets the
/// terminal background; with `adjust_palette` (explicit colors — CLI flag
/// or picker) it also sets a black/white contrast foreground and shifts the
/// ANSI 0–15 palette to keep WCAG 4.5:1 against the new background (the Mac
/// applyColorScheme/applyPaletteForColor). Every caller passes true today —
/// a split's inherited tint included, as Mac applies one through
/// `applyPaletteForColor` (T2310); false sets the background alone.
pub fn applyBackgroundTint(
    self: *Surface,
    rgb: color_math.Rgb,
    adjust_palette: bool,
) void {
    if (!self.core_surface_ready) return;
    self.background_tint = rgb;
    // T3176: the tint is persisted per pane (`Leaf.tint`), and a tint change
    // touches nothing else the manifest watches - save it now, as Mac does.
    self.app.markLayoutDirty();

    {
        // Terminal color state is shared with the IO thread — mutate under
        // the renderer mutex like every other GUI-thread terminal access.
        //
        // ONE hold for the whole scheme, deliberately: the renderer can
        // draw between two holds, and a frame that has the new background
        // but the old foreground is the unreadable flash T150 exists to
        // remove (Mac `applyBackgroundForColor`).
        self.core_surface.renderer_state.mutex.lock();
        defer self.core_surface.renderer_state.mutex.unlock();
        const t = &self.core_surface.io.terminal;
        t.colors.background.set(.{ .r = rgb.r, .g = rgb.g, .b = rgb.b });
        if (adjust_palette) {
            const s = color_math.scheme(rgb);
            const fg: terminal.color.RGB = .{
                .r = s.foreground.r,
                .g = s.foreground.g,
                .b = s.foreground.b,
            };
            t.colors.foreground.set(fg);
            for (s.palette, 0..) |c, i| {
                t.colors.palette.set(@intCast(i), .{ .r = c.r, .g = c.g, .b = c.b });
            }

            // The base 16 are readable now, but 256-color content — prompt
            // greys from the grayscale ramp, cube colors — still carries
            // the OLD background's lightness, and nothing else ever
            // revisits indices 16–255. Regenerate them from the adjusted
            // base-16 and the new bg/fg; `harmonious` keeps each entry's
            // contrast RELATIVE to the background, which is what lets a
            // dark-theme prompt stay legible when the background goes
            // light (Mac `ghostty_surface_regenerate_palette`).
            const generated = terminal.color.generate256Color(
                t.colors.palette.current,
                .initEmpty(),
                .{ .r = rgb.r, .g = rgb.g, .b = rgb.b },
                fg,
                true,
            );
            // Adopt only the cube/ramp — the base 16 were just adjusted.
            @memcpy(t.colors.palette.current[16..], generated[16..]);

            t.flags.dirty.palette = true;
        }
    }

    // Keep the themed scrollbar in tune with the new background.
    if (self.scrollbar) |sb| {
        const fg = self.app.config.foreground.toTerminalRGB();
        sb.setTheme(.{ .r = rgb.r, .g = rgb.g, .b = rgb.b }, fg);
    }

    // Truecolor content is beyond every palette above: a program that
    // emitted `38;2;r;g;b` picked those channels for the background it saw
    // at startup and is never told the background moved. Have the renderer
    // enforce a floor per cell at draw time instead — it clamps upward
    // only, so it can never weaken the user's `minimum-contrast`.
    if (adjust_palette) {
        _ = self.core_surface.renderer_thread.mailbox.push(.{
            .min_contrast = @floatCast(color_math.runtime_min_contrast),
        }, .{ .forever = {} });
    }

    self.core_surface.renderer_thread.wakeup.notify() catch {};
}

/// Where a glass pane sits on its window's desk (T1833); shared with the
/// viewer pane, which paints the same sheet (T1885).
pub const GlassBackdrop = pane_elevation.GlassBackdrop;

/// Hand the renderer this pane's slice of the desk to draw its glass sheet
/// over (T1833), or (null) take it away. The slice is a quarter of the
/// pane's size, or the desk's glass copy's scale when it is cropped from one
/// (an eighth at 4K, T2955): the gradient has no detail to lose, the texture
/// is sampled linearly, and a divider drag re-sends it every frame the pane
/// moves.
/// `desk` is the window's rendered desk when it has one at `spec`'s size: the
/// slice is then cropped out of it rather than evaluated again (T1907), which
/// is 4.7ms a large pane in Debug on every drag move. False when the renderer
/// is not up yet - nothing was sent.
pub fn setPaneBackdrop(self: *Surface, spec: ?GlassBackdrop, desk: ?PaneDesk.Backdrop) bool {
    if (!self.core_surface_ready) return false;
    // Recycled buffers (T2946): a glide sends every moved pane a new slice
    // each tick, and fresh memory cost ~1.6 us a page in faults on this thread.
    const alloc = backdrop_pool.allocator();
    const msg: ?rendererpkg.Message.PaneBackdrop = if (spec) |b| blk: {
        const rw = b.rect[2] - b.rect[0];
        const rh = b.rect[3] - b.rect[1];
        if (rw <= 0 or rh <= 0) return false;
        // The desk on screen, a drag's larger canvas included (T2712).
        const rendered: ?PaneDesk.Backdrop = if (desk) |d|
            (if (desk_palette.deskCoversRegion(d.w, d.h, b.rect)) d else null)
        else
            null;
        // The slice's scale: its glass copy's when it is cropped from one.
        const div: usize = if (rendered) |d| (if (d.glass_copy) |q| q.div else 4) else 4;
        const bw = desk_palette.glassCopySize(@intCast(rw), div);
        const bh = desk_palette.glassCopySize(@intCast(rh), div);
        const data = alloc.alloc(u8, bw * bh * 4) catch return false;
        if (rendered) |d| if (d.glass_copy) |q| {
            // The desk's glass copy (T2947), at the slice's own scale: a row
            // copy per slice row, not a 4K desk row read per texel.
            const sx = @as(f32, @floatFromInt(q.w)) / @as(f32, @floatFromInt(d.w));
            const sy = @as(f32, @floatFromInt(q.h)) / @as(f32, @floatFromInt(d.h));
            desk_palette.cropCopyRgba(
                data,
                bw,
                bh,
                q.pixels,
                q.w,
                q.h,
                @as(f32, @floatFromInt(b.rect[0])) * sx,
                @as(f32, @floatFromInt(b.rect[1])) * sy,
                @as(f32, @floatFromInt(rw)) * sx,
                @as(f32, @floatFromInt(rh)) * sy,
            );
        } else desk_palette.cropDeskRegionRgba(
            data,
            bw,
            bh,
            d.pixels,
            @intCast(d.w),
            @intCast(d.h),
            @floatFromInt(b.rect[0]),
            @floatFromInt(b.rect[1]),
            @floatFromInt(rw),
            @floatFromInt(rh),
        ) else desk_palette.renderDeskRegionRgba(
            data,
            bw,
            bh,
            @floatFromInt(b.full_w),
            @floatFromInt(b.full_h),
            @floatFromInt(b.rect[0]),
            @floatFromInt(b.rect[1]),
            @floatFromInt(rw),
            @floatFromInt(rh),
            b.palette,
        );
        break :blk .{
            .alloc = alloc,
            .data = data,
            .width = @intCast(bw),
            .height = @intCast(bh),
            // The sheet's tint only (T2086): a dimmed terminal's fade is
            // the desk wash laid over the whole pane, text included.
            .opacity = 1 - b.sheet.t,
        };
    } else null;
    _ = self.core_surface.renderer_thread.mailbox.push(.{ .pane_backdrop = msg }, .{ .forever = {} });
    self.core_surface.renderer_thread.wakeup.notify() catch {};
    return true;
}

/// Context menu "Background Color..." (T67): the common color dialog seeded
/// with the pane's effective background; OK applies the full color scheme
/// (bg + contrast fg + palette), the Windows-native analog of the Mac's
/// NSColorPanel picker.
pub fn pickBackgroundColor(self: *Surface) void {
    // Dialog custom-color slots persist for the app session (statics — the
    // common dialog expects caller-owned storage).
    const S = struct {
        var custom_colors: [16]u32 = @splat(0x00FFFFFF);
    };
    const current = self.effectiveBackground();
    var cc: w32.CHOOSECOLORW = .{
        .hwndOwner = self.hwnd,
        .rgbResult = colorref(current),
        .lpCustColors = &S.custom_colors,
        .Flags = w32.CC_RGBINIT | w32.CC_FULLOPEN | w32.CC_ANYCOLOR,
    };
    if (w32.ChooseColorW(&cc) == 0) return; // cancelled
    self.applyBackgroundTint(fromColorref(cc.rgbResult), true);
}

/// COLORREF is 0x00BBGGRR.
fn colorref(rgb: color_math.Rgb) u32 {
    return @as(u32, rgb.r) | (@as(u32, rgb.g) << 8) | (@as(u32, rgb.b) << 16);
}

fn fromColorref(cr: u32) color_math.Rgb {
    return .{
        .r = @truncate(cr & 0xFF),
        .g = @truncate((cr >> 8) & 0xFF),
        .b = @truncate((cr >> 16) & 0xFF),
    };
}

/// Handle WM_MOUSEMOVE.
pub fn handleMouseMove(self: *Surface, lparam: isize) void {
    if (!self.core_surface_ready) return;
    const x: f32 = @floatFromInt(@as(i16, @truncate(@as(isize, lparam & 0xFFFF))));
    // The grid's y, below the banner band a spanning window carries (T2567).
    const y: f32 = @floatFromInt(banner_layout.gridY(cursorFromLparam(lparam).y, self.gridBand()));
    self.noteCursorFromLparam(lparam);

    if (self.app.config.@"focus-follows-mouse") self.focusFollowsMouse(lparam);

    // Pass modifiers so the core can detect Ctrl+hover for link highlighting.
    const mods = getModifiers();

    self.core_surface.cursorPosCallback(.{ .x = x, .y = y }, mods) catch |err| {
        log.err("cursor pos callback error: {}", .{err});
    };
}

/// T75: `focus-follows-mouse` — focus the split pane under the pointer on
/// mouse-move (Mac SurfaceView mouseMoved / GTK surface parity).
fn focusFollowsMouse(self: *Surface, lparam: isize) void {
    const hwnd = self.hwnd orelse return;

    // Gate on real pointer motion in SCREEN coordinates: Windows delivers
    // WM_MOUSEMOVE to whatever appears under a stationary cursor (split
    // created/closed, pane shown), and a pane materializing under the
    // mouse must not yank keyboard focus from the pane the user is
    // typing in. Screen coords (not client) so the guard still holds
    // when the message arrives at a DIFFERENT pane than the last one.
    var pt: w32.POINT = .{
        .x = @intCast(@as(i16, @truncate(@as(isize, lparam & 0xFFFF)))),
        .y = @intCast(@as(i16, @truncate(@as(isize, (lparam >> 16) & 0xFFFF)))),
    };
    if (w32.ClientToScreen(hwnd, &pt) == 0) return;
    const moved = if (self.app.ffm_last_screen_pos) |last|
        pt.x != last.x or pt.y != last.y
    else
        // First event since launch: no motion proven — record only.
        false;
    self.app.ffm_last_screen_pos = pt;
    if (!moved) return;

    if (w32.GetFocus() == hwnd) return;

    // Only move focus between panes of the ACTIVE window. Hovering an
    // inactive window must not activate it (Windows convention: hover
    // never raises), and an open popup — command palette, rename /
    // confirm dialog, machine chooser, all separate active windows —
    // must not have its focus stolen by a stray move over the terminal.
    const parent_hwnd = self.parent_window.hwnd orelse return;
    if (!w32.windowIsActive(parent_hwnd)) return;

    App.deferSetFocus(hwnd); // T48: never SetFocus inside a WndProc
}

/// The paths an HDROP names, as the text a pane receives for them
/// (`path_paste`: space-joined, quoted on whitespace). Shared by a drop onto
/// the pane and a paste of a clipboard holding only files (T3581), so the two
/// routes cannot disagree. `DragQueryFileW` reads both the wide and the ANSI
/// `DROPFILES` shape. Null when nothing is named or on allocation failure;
/// caller frees.
fn hdropText(alloc: Allocator, hdrop: w32.HDROP) ?[]u8 {
    // Number of files (passing 0xFFFFFFFF as iFile).
    const count = w32.DragQueryFileW(hdrop, 0xFFFFFFFF, null, 0);
    if (count == 0) return null;

    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(alloc);

    var i: u32 = 0;
    while (i < count) : (i += 1) {
        // First call with NULL gets length (in chars, excluding NUL).
        const u16_len = w32.DragQueryFileW(hdrop, i, null, 0);
        if (u16_len == 0) continue;
        const u16_buf = alloc.alloc(u16, u16_len + 1) catch return null;
        defer alloc.free(u16_buf);
        const got = w32.DragQueryFileW(hdrop, i, u16_buf.ptr, @intCast(u16_buf.len));
        if (got == 0) continue;

        // UTF-16 → UTF-8.
        const utf8_buf = alloc.alloc(u8, u16_buf.len * 4) catch return null;
        defer alloc.free(utf8_buf);
        // The destination is sized from the source (4 bytes per unit covers
        // the worst case), so nothing truncates here; the bounded call is the
        // house rule rather than a fix (T990).
        const utf8_len = utf16_text.toUtf8Truncating(utf8_buf, u16_buf[0..got]);
        path_paste.append(alloc, &buf, utf8_buf[0..utf8_len]) catch return null;
    }

    if (buf.items.len == 0) {
        buf.deinit(alloc);
        return null;
    }
    return buf.toOwnedSlice(alloc) catch null;
}

/// Handle WM_DROPFILES — a file (or files) was dropped onto this
/// surface. Paste the paths (`hdropText`) into the terminal at the cursor.
pub fn handleDropFiles(self: *Surface, wparam: usize) void {
    if (!self.core_surface_ready) return;
    const hdrop: w32.HDROP = @ptrFromInt(wparam);
    defer w32.DragFinish(hdrop);

    const alloc = self.app.core_app.alloc;
    const text = hdropText(alloc, hdrop) orelse return;
    defer alloc.free(text);

    // Send through keyCallback as text so it goes through the same
    // path as IME/clipboard input (PTY-bound, encoding-correct).
    _ = self.core_surface.keyCallback(.{
        .action = .press,
        .key = .unidentified,
        .mods = .{},
        .consumed_mods = .{},
        .composing = false,
        .utf8 = text,
        .unshifted_codepoint = 0,
    }) catch |err| {
        log.err("drop-files keyCallback: {}", .{err});
    };
}

/// Handle WM_MOUSEWHEEL (vertical) and WM_MOUSEHWHEEL (horizontal).
/// `axis` selects which scroll axis to deliver the delta on.
pub fn handleMouseWheel(self: *Surface, wparam: usize, axis: enum { vertical, horizontal }) void {
    if (!self.core_surface_ready) return;
    // The high word of wparam contains the wheel delta (signed).
    // One detent (WHEEL_DELTA) is one discrete "tick"; the core then
    // applies mouse-scroll-multiplier (discrete default 3), which
    // matches the Windows 3-lines-per-notch convention. Do NOT also
    // apply SPI_GETWHEELSCROLLLINES here — that double-multiplies
    // (verified 9 lines/notch, test/win32/wheel-scroll.ps1).
    const raw_delta: i16 = @bitCast(@as(u16, @intCast((wparam >> 16) & 0xFFFF)));

    // T59b: with hero mode active and the cursor over the owner-painted
    // carousel column, the wheel scrolls the carousel, not the terminal.
    // Fallback path for wheel-follows-focus routing — under the Win10+
    // "scroll inactive windows on hover" default the parent window gets
    // the message directly and this never fires.
    if (axis == .vertical and self.parent_window.heroWheelScreenCursor(raw_delta)) return;

    const delta: f64 = @as(f64, @floatFromInt(raw_delta)) / @as(f64, @floatFromInt(w32.WHEEL_DELTA));

    const scroll_mods: input.ScrollMods = .{};

    // Win32 horizontal wheel positive-right; core API positive-right also.
    const xoff: f64 = if (axis == .horizontal) delta else 0;
    const yoff: f64 = if (axis == .vertical) delta else 0;
    self.core_surface.scrollCallback(xoff, yoff, scroll_mods) catch |err| {
        log.err("scroll callback error: {}", .{err});
    };
}

/// Handle WM_IME_STARTCOMPOSITION — an IME composition session has begun.
/// Position the candidate window near the terminal cursor and let Windows
/// show its default composition UI.
pub fn handleImeStartComposition(self: *Surface) void {
    self.ime_composing = true;
    // Drop any buffered high surrogate so it can't pair with IME output.
    self.high_surrogate = 0;
    self.positionImeWindow();
}

/// Handle WM_IME_ENDCOMPOSITION — the IME composition session has ended.
pub fn handleImeEndComposition(self: *Surface) void {
    self.ime_composing = false;
    // Clear any leftover inline preedit (e.g. composition cancelled with Esc).
    if (self.core_surface_ready) {
        self.core_surface.preeditCallback(null) catch {};
    }
}

/// Handle WM_IME_COMPOSITION — intermediate or final text from the IME.
/// When the result string is available (GCS_RESULTSTR), extract it and
/// send it to the terminal. Returns true if we handled the result string.
pub fn handleImeComposition(self: *Surface, lparam: isize) bool {
    if (!self.core_surface_ready) return false;

    const flags: u32 = @intCast(lparam & 0xFFFFFFFF);

    // Intermediate composition text: mirror it inline at the cursor via the
    // core's preedit (underlined, like macOS/GTK) instead of the default
    // floating composition window (suppressed via WM_IME_SETCONTEXT).
    if (flags & w32.GCS_RESULTSTR == 0) {
        if (flags & w32.GCS_COMPSTR != 0) {
            self.updateImePreedit();
            return true;
        }
        return false;
    }

    // Result string: clear the inline preedit, then commit the text below.
    self.core_surface.preeditCallback(null) catch {};

    const hwnd = self.hwnd orelse return false;
    const himc = w32.ImmGetContext(hwnd) orelse return false;
    defer _ = w32.ImmReleaseContext(hwnd, himc);

    // Query the length of the result string (in bytes).
    const byte_len = w32.ImmGetCompositionStringW(himc, w32.GCS_RESULTSTR, null, 0);
    if (byte_len <= 0) return false;
    // The W variant always returns an even byte count, but reject odd
    // values defensively rather than panicking via @divExact.
    if (byte_len & 1 != 0) return false;

    const u16_len: usize = @intCast(@divTrunc(byte_len, 2));

    // Stack buffer for typical IME results (up to 64 UTF-16 code units).
    var stack_buf: [64]u16 = undefined;

    if (u16_len <= stack_buf.len) {
        const got = w32.ImmGetCompositionStringW(himc, w32.GCS_RESULTSTR, &stack_buf, @intCast(byte_len));
        if (got <= 0) return false;
        if (got & 1 != 0) return false;
        const actual_len: usize = @intCast(@divTrunc(got, 2));
        self.sendImeText(stack_buf[0..actual_len]);
    } else {
        // Unusual: very long composition. Allocate on the heap.
        const alloc = self.app.core_app.alloc;
        const buf = alloc.alloc(u16, u16_len) catch return false;
        defer alloc.free(buf);
        const got = w32.ImmGetCompositionStringW(himc, w32.GCS_RESULTSTR, buf.ptr, @intCast(byte_len));
        if (got <= 0) return false;
        if (got & 1 != 0) return false;
        const actual_len: usize = @intCast(@divTrunc(got, 2));
        self.sendImeText(buf[0..actual_len]);
    }

    // GCS_RESULTSTR and GCS_COMPSTR can arrive together (e.g. an IME commits
    // a syllable while starting the next). We cleared the preedit above for
    // the result; re-mirror the new composition so it isn't invisible until
    // the next keystroke.
    if (flags & w32.GCS_COMPSTR != 0) self.updateImePreedit();

    // Reposition the IME window for the next composition
    self.positionImeWindow();
    return true;
}

/// Convert a UTF-16 IME result to UTF-8 and send it to the terminal.
/// Read the current GCS_COMPSTR composition string and mirror it into the
/// core's preedit so it renders inline at the cursor. An empty composition
/// clears the preedit.
fn updateImePreedit(self: *Surface) void {
    const hwnd = self.hwnd orelse return;
    const himc = w32.ImmGetContext(hwnd) orelse return;
    defer _ = w32.ImmReleaseContext(hwnd, himc);

    var buf16: [128]u16 = undefined;
    const byte_len = w32.ImmGetCompositionStringW(himc, w32.GCS_COMPSTR, null, 0);
    if (byte_len <= 0 or byte_len & 1 != 0) {
        self.core_surface.preeditCallback(null) catch {};
        return;
    }
    const u16_len: usize = @intCast(@divTrunc(byte_len, 2));
    if (u16_len > buf16.len) {
        // Absurdly long composition; clear rather than truncate mid-pair.
        self.core_surface.preeditCallback(null) catch {};
        return;
    }
    const got = w32.ImmGetCompositionStringW(himc, w32.GCS_COMPSTR, &buf16, @intCast(byte_len));
    if (got <= 0 or got & 1 != 0) return;
    const n: usize = @intCast(@divTrunc(got, 2));

    // Worst case 3 bytes of UTF-8 per UTF-16 code unit — and the bounded
    // conversion (T990) rather than the sizing comment alone.
    var buf8: [buf16.len * 3]u8 = undefined;
    const len8 = utf16_text.toUtf8Truncating(&buf8, buf16[0..n]);
    self.core_surface.preeditCallback(if (len8 == 0) null else buf8[0..len8]) catch |err| {
        log.warn("preeditCallback failed err={}", .{err});
    };
}

fn sendImeText(self: *Surface, utf16: []const u16) void {
    // In Win32 Input Mode, send each character as a Win32 input event
    // so ConPTY can reconstruct the full Unicode codepoints.
    if (self.isWin32InputMode()) {
        for (utf16) |code_unit| {
            self.sendWin32CharEvent(code_unit);
        }
        return;
    }

    // Convert UTF-16LE to UTF-8 in a stack buffer, IN CHUNKS (T990). The
    // buffer used to be sized by a guess at how much anyone would commit at
    // once ("256 bytes covers even long CJK phrases") and converted with
    // `std.unicode.utf16LeToUtf8`, which does not bounds-check its
    // destination — an 86-character CJK commit, or a paste through the IME,
    // panicked the app instead of typing. Truncating would be the wrong
    // answer here too, since this is the user's actual text and not a search
    // needle, so send as many whole codepoints as fit and continue from where
    // the conversion stopped: the terminal sees the same bytes, just in more
    // than one callback.
    var rest = utf16;
    while (rest.len > 0) {
        var utf8_buf: [256]u8 = undefined;
        const converted = utf16_text.toUtf8Counting(&utf8_buf, rest);
        if (converted.bytes == 0) {
            // A whole codepoint always fits in 256 bytes, so nothing consumed
            // means malformed UTF-16 (a dangling surrogate half). Stop rather
            // than spin.
            log.warn("IME text stopped at malformed UTF-16", .{});
            return;
        }
        rest = rest[converted.units..];

        // Send through keyCallback with .unidentified key — this is the
        // standard path for IME/text input (same as GTK's imCommit).
        _ = self.core_surface.keyCallback(.{
            .action = .press,
            .key = .unidentified,
            .mods = .{},
            .consumed_mods = .{},
            .composing = false,
            .utf8 = utf8_buf[0..converted.bytes],
        }) catch |err| {
            log.err("IME text callback error: {}", .{err});
            return;
        };
    }
}

/// Position the IME candidate/composition window near the terminal cursor.
fn positionImeWindow(self: *Surface) void {
    const hwnd = self.hwnd orelse return;
    const himc = w32.ImmGetContext(hwnd) orelse return;
    defer _ = w32.ImmReleaseContext(hwnd, himc);

    // Use the core surface's imePoint() which calculates the cursor
    // position in pixels from the terminal grid, accounting for padding
    // and content scale.
    var pos = w32.POINT{ .x = 0, .y = 0 };
    if (self.core_surface_ready) {
        const ime_pos = self.core_surface.imePoint();
        pos.x = @intFromFloat(ime_pos.x);
        // imePoint is a grid point; the IME wants the window's (T2567).
        pos.y = banner_layout.clientY(@intFromFloat(ime_pos.y), self.gridBand());
    }
    // comp-present.ps1 section I's oracle (T2567).
    log.debug("pane ime point={d},{d} band={d}", .{ pos.x, pos.y, self.gridBand() });

    const cf = w32.COMPOSITIONFORM{
        .dwStyle = w32.CFS_POINT,
        .ptCurrentPos = pos,
        .rcArea = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },
    };
    _ = w32.ImmSetCompositionWindow(himc, &cf);
}

// -----------------------------------------------------------------------
// Win32 Input Mode (mode 9001)
// -----------------------------------------------------------------------

/// Check if Win32 Input Mode is active. This mode is requested by ConPTY
/// via \x1b[?9001h and causes key events to be sent as
/// \x1b[Vk;Sc;Uc;Kd;Cs;Rc_ sequences.
pub fn isWin32InputMode(self: *Surface) bool {
    // PRIORITY (T114): every keystroke asks this on the GUI thread, so a lost
    // race here is felt directly as unresponsive typing into a busy pane.
    self.core_surface.renderer_state.lockPriority();
    defer self.core_surface.renderer_state.unlockPriority();
    return self.core_surface.io.terminal.modes.get(.win32_input);
}

/// The terminal state one key event needs, read under ONE priority lock
/// (T3066). Before this a press in Win32 Input Mode took the renderer mutex
/// three times - the mode check here, the core's encodeKey re-reading the same
/// mode with a plain lock, and the kitty bridge's encoder options - and each
/// cycle could wait behind a flooding IO thread.
const KeyModeSnapshot = struct {
    win32_input: bool,
    encode: input.key_encode.Options,
};

fn keyModeSnapshot(self: *Surface) KeyModeSnapshot {
    self.core_surface.renderer_state.lockPriority();
    defer self.core_surface.renderer_state.unlockPriority();
    const t = &self.core_surface.io.terminal;
    return .{
        .win32_input = t.modes.get(.win32_input),
        .encode = input.key_encode.Options.fromTerminal(t),
    };
}

/// Encode and send a key event in Win32 Input Mode format.
/// Format: \x1b[Vk;Sc;Uc;Kd;Cs;Rc_
fn sendWin32InputEvent(self: *Surface, vk: u16, lparam: isize, action: input.Action) void {
    const scancode: u16 = @intCast((lparam >> 16) & 0xFF);
    const extended = (lparam & (1 << 24)) != 0;
    const repeat_count: u16 = @intCast(lparam & 0xFFFF);
    const key_down: u1 = if (action == .press or action == .repeat) 1 else 0;

    // A key that reaches the pty is input the user sent (T3133): this path
    // bypasses `keyCallback`, which is where the core records it. A lone
    // modifier is not - it is how every chord starts, and counting it would
    // make Ctrl+Shift+W on a fresh shell ask, since its Ctrl goes out here.
    if (key_down == 1 and !isModifierVk(vk)) self.core_surface.user_input_sent = true;

    // Get the Unicode character for this key via ToUnicode. Skip
    // modifier-only keys: they never produce a character and calling
    // ToUnicode for them is one of the ways the per-thread kernel
    // keyboard state can drift over time.
    var unicode_char: u16 = 0;
    if (key_down == 1 and !isModifierVk(vk)) {
        var keyboard_state: [256]u8 = undefined;
        if (w32.GetKeyboardState(&keyboard_state) != 0) {
            var utf16_buf: [4]u16 = undefined;
            const result = w32.ToUnicode(
                @intCast(vk),
                @intCast(scancode),
                &keyboard_state,
                &utf16_buf,
                utf16_buf.len,
                0,
            );
            if (result > 0) {
                // Composed (or literal) char — possibly produced by
                // combining with a previously-pending dead key. Only the
                // first UTF-16 code unit is captured; supplementary-plane
                // compositions (result == 2, surrogate pair) are truncated
                // to the high surrogate. This is a Win32 Input Mode protocol
                // limitation: the Uc field is 16-bit.
                unicode_char = utf16_buf[0];
            } else if (result < 0) {
                // VK is a dead key. ToUnicode stored it in the queue's
                // dead-key state; the next press's ToUnicode call will
                // compose with it. Send Uc=0 so applications reading the
                // sequence don't see a stray dead char. The state is safe
                // to keep because App.run skips TranslateMessage for
                // surface windows — we are the only consumer.
                unicode_char = 0;
            }
        }
    }

    // Build the Win32 dwControlKeyState bitmask.
    var ctrl_state: u32 = 0;
    if (w32.GetKeyState(@as(i32, w32.VK_RSHIFT)) < 0 or
        w32.GetKeyState(@as(i32, w32.VK_LSHIFT)) < 0 or
        w32.GetKeyState(@as(i32, w32.VK_SHIFT)) < 0)
        ctrl_state |= 0x0010; // SHIFT_PRESSED
    if (w32.GetKeyState(@as(i32, w32.VK_LCONTROL)) < 0)
        ctrl_state |= 0x0008; // LEFT_CTRL_PRESSED
    if (w32.GetKeyState(@as(i32, w32.VK_RCONTROL)) < 0)
        ctrl_state |= 0x0004; // RIGHT_CTRL_PRESSED
    if (w32.GetKeyState(@as(i32, w32.VK_LMENU)) < 0)
        ctrl_state |= 0x0002; // LEFT_ALT_PRESSED
    if (w32.GetKeyState(@as(i32, w32.VK_RMENU)) < 0)
        ctrl_state |= 0x0001; // RIGHT_ALT_PRESSED
    if (w32.GetKeyState(@as(i32, w32.VK_CAPITAL)) & 1 != 0)
        ctrl_state |= 0x0080; // CAPSLOCK_ON
    if (w32.GetKeyState(@as(i32, w32.VK_NUMLOCK)) & 1 != 0)
        ctrl_state |= 0x0020; // NUMLOCK_ON
    if (w32.GetKeyState(@as(i32, w32.VK_SCROLL)) & 1 != 0)
        ctrl_state |= 0x0040; // SCROLLLOCK_ON
    if (extended)
        ctrl_state |= 0x0100; // ENHANCED_KEY

    self.writeWin32InputSequence(vk, scancode, unicode_char, key_down, ctrl_state, repeat_count);
}

/// Send a key the program asked for in kitty / modifyOtherKeys form as the
/// encoder's bytes, one Win32 Input Mode char event per byte, which conhost
/// passes through verbatim (T2693; the why is `kitty_key_bridge.zig`).
/// Returns false when the key should go out as its key record as before.
/// `opts` is the key event's `keyModeSnapshot` (T3066), so this takes no lock.
fn sendKittyBridgedKey(self: *Surface, opts: input.key_encode.Options, key: input.Key, mods: input.Mods, action: input.Action) bool {
    var buf: [64]u8 = undefined;
    const bytes = kitty_key_bridge.encode(&buf, opts, action, key, mods) orelse return false;
    if (bytes.len == 0) return true;
    // Input the user sent (T3133); see `sendWin32InputEvent`.
    if (action != .release) self.core_surface.user_input_sent = true;
    log.debug("kitty key bridge: key={s} bytes={d}", .{ @tagName(key), bytes.len });
    // One write for the whole sequence, so conhost queues every record before
    // the program's next read and the reader sees the sequence in one piece
    // rather than an ESC [ 1 fragment followed by the rest.
    var seq_buf: [2048]u8 = undefined;
    var w: std.Io.Writer = .fixed(&seq_buf);
    for (bytes) |b| {
        w.print("\x1b[0;0;{d};1;0;1_\x1b[0;0;{d};0;0;1_", .{ b, b }) catch return false;
    }
    const msg = termio.Message.writeReq(self.app.core_app.alloc, w.buffered()) catch return false;
    self.core_surface.io.queueMessage(msg, .unlocked);
    return true;
}

/// Send a Win32 Input Mode event for a WM_CHAR character (IME, PostMessage, etc.)
/// These are characters without a corresponding WM_KEYDOWN, so we send a
/// synthetic key event with vk=0, sc=0.
pub fn sendWin32CharEvent(self: *Surface, char_code: u16) void {
    // An IME commit or injected character is input the user sent (T3133);
    // like `sendWin32InputEvent`, this never passes through `keyCallback`.
    self.core_surface.user_input_sent = true;
    // Key-down event with the Unicode character
    self.writeWin32InputSequence(0, 0, char_code, 1, 0, 1);
    // Key-up event
    self.writeWin32InputSequence(0, 0, char_code, 0, 0, 1);
}

/// Format and write a Win32 input sequence directly to the PTY,
/// bypassing keyCallback to avoid side effects (selection clearing,
/// modifier tracking, cursor hiding, etc.).
/// Format: \x1b[Vk;Sc;Uc;Kd;Cs;Rc_
fn writeWin32InputSequence(
    self: *Surface,
    vk: u16,
    sc: u16,
    uc: u16,
    kd: u1,
    cs: u32,
    rc: u16,
) void {
    var buf: [64]u8 = undefined;
    const seq = std.fmt.bufPrint(&buf, "\x1b[{};{};{};{};{};{}_", .{
        vk, sc, uc, kd, cs, rc,
    }) catch return;

    // Write directly to the PTY via the IO queue.
    const msg = termio.Message.writeReq(
        self.app.core_app.alloc,
        seq,
    ) catch return;
    self.core_surface.io.queueMessage(msg, .unlocked);
}

/// Block until the renderer has presented a frame at `awaited_size`, or the
/// pass's one-frame budget runs out (T1476), and say which of the two it was
/// and whether a present woke it on the way (T1035).
///
/// The serial half of the batched loop in `Window.endFrameWaitBatch`, and it
/// exists for the same reason: a signalled event only says a frame landed, and
/// the frame that lands first after a resize is routinely the one the renderer
/// had already started at the OLD size.
/// The reveal of a pane that opened out of its strip hidden (T2940): it is
/// about to be shown at the size it was last resized to without a wait, so if
/// its renderer has not presented that size yet, wait for it here - once, at
/// the one moment it matters - instead of on every hidden resize. Recorded as
/// a frame wait. Returns whether it had to wait.
pub fn awaitRevealFrame(self: *Surface) bool {
    if (!resize_paint.presentIsStale(self.awaited_size, self.presented_size.load(.acquire))) return false;
    var timer = if (self.parent_window.drag_perf_on) std.time.Timer.start() catch null else null;
    const outcome = self.waitForAwaitedFrame();
    self.parent_window.addFrameWait(if (timer) |*t| t.read() / std.time.ns_per_us else 0, outcome);
    return true;
}

fn waitForAwaitedFrame(self: *Surface) drag_perf.WaitOutcome {
    const event = self.frame_event orelse return .{};
    var budget = std.time.Timer.start() catch null;
    var timed_out = false;
    var answered = false;
    var blocked = false;
    while (true) {
        // Reset before reading, so a signal cleared here belongs to a frame
        // whose size the load below can already see.
        _ = w32.ResetEvent(event);
        if (!resize_paint.presentIsStale(
            self.awaited_size,
            self.presented_size.load(.acquire),
        )) return .{ .woken = answered, .blocked = blocked };
        if (timed_out or (answered and self.parent_window.frame_wait_any)) {
            self.parent_window.noteStalePresent();
            return .{ .timed_out = true, .woken = answered, .blocked = blocked };
        }
        const spent_ms = if (budget) |*t| t.read() / std.time.ns_per_ms else drag_perf.frame_wait_ms;
        if (spent_ms >= drag_perf.frame_wait_ms) {
            timed_out = true;
            continue; // one last look before giving up
        }
        blocked = true;
        const rc = w32.WaitForSingleObject(
            event,
            @intCast(drag_perf.frame_wait_ms - spent_ms),
        );
        if (rc == w32.WAIT_TIMEOUT) timed_out = true else answered = true;
    }
}

/// Renderer thread, once per drawn frame: should this frame carry one of the
/// frame lab's planted defects (T2383)? Only frames that found the pane at a
/// new size count, so `erase@12` means "this pane's twelfth resize frame" -
/// mid-drag, whatever the drag's speed. With no plan armed it is one load of
/// an all-zero struct.
pub fn labPlantOnFrame(self: *Surface, size_changed: bool) lab_plant.FrameFire {
    const plan = lab_plant.plan();
    if (!size_changed or (plan.erase == 0 and plan.stale == 0)) return .none;
    self.lab_resize_frames +|= 1;
    const fire = plan.frameFire(self.lab_resize_frames);
    switch (fire) {
        .none => {},
        .erase => lab_plant.noteFired(.erase, self.lab_resize_frames),
        .stale => lab_plant.noteFired(.stale, self.lab_resize_frames),
    }
    return fire;
}

/// Renderer thread, at each frame's end: the stack trace's present line
/// (T2485 D22), a swap or a dropped frame at the size it was drawn for.
pub fn tracePresent(self: *Surface, drawn: u64, swapped: bool) void {
    if (swapped) _ = self.swap_seq.fetchAdd(1, .release);
    Window.tracePresent(self.hwnd, drawn, swapped);
}

/// Renderer thread, just before its swap: where the swap began, for the
/// stack trace's present line (T2732).
pub fn traceSwapBegin(self: *Surface) void {
    _ = self;
    Window.traceSwapBegin();
}

/// UI thread (T2666): hold this pane's next frame at `size` (packed, the
/// size `awaited_size` names) before its swap, until `releaseSwapHold`.
/// Reset the release before publishing the size, so a renderer that sees the
/// size always finds the event unsignaled.
pub fn armSwapHold(self: *Surface, size: u64) bool {
    const release = self.swap_release orelse return false;
    if (size == 0) return false;
    _ = w32.ResetEvent(release);
    self.swap_hold_size.store(size, .release);
    return true;
}

/// UI thread (T2666): let a held frame swap. Clear the size first, so a
/// renderer arriving after this never waits; one already waiting is woken.
pub fn releaseSwapHold(self: *Surface) void {
    self.swap_hold_size.store(0, .release);
    if (self.swap_release) |e| _ = w32.SetEvent(e);
}

/// Renderer thread, right before the swap (T2666): when the UI thread is
/// holding frames at the size this one was drawn at, wait for its release -
/// bounded, so a release that never comes costs one frame's timing and never
/// a stuck pane. A frame at any other size (one begun before the layout moved
/// the pane) swaps at once: holding it would hold up the frame the layout is
/// waiting for. The layout's wait was already answered by `signalFrameDrawn`,
/// which the generic renderer calls before this swap.
pub fn holdSwap(self: *Surface, drawn: u64) void {
    const want = self.swap_hold_size.load(.acquire);
    if (want == 0 or want != drawn) return;
    const release = self.swap_release orelse return;
    self.traceStage("swap-held");
    // Published before the wait so the window's gather sees this frame ready.
    self.swap_waiting_size.store(drawn, .release);
    defer self.swap_waiting_size.store(0, .release);
    if (w32.WaitForSingleObject(release, resize_burst.hold_timeout_ms) == w32.WAIT_TIMEOUT) {
        self.traceStage("swap-hold-timeout");
        // One frame's timing, not every frame's (T2713): drop the hold this
        // frame waited on, unless the UI thread has armed a new one meanwhile.
        _ = self.swap_hold_size.cmpxchgStrong(drawn, 0, .acq_rel, .acquire);
    }
}

/// UI thread (T2666): this pane has nothing left to gather for the burst -
/// no hold armed, or its renderer is already waiting in `holdSwap` with the
/// held size drawn.
pub fn burstGathered(self: *Surface) bool {
    return resize_burst.gathered(
        self.swap_hold_size.load(.acquire),
        self.swap_waiting_size.load(.acquire),
    );
}

/// Renderer thread: the stack trace's verify line (T2485 D22 `verify`), the
/// attempt at which the back buffer took a first frame at a new size.
pub fn traceVerify(self: *Surface, drawn: u64, tries: u8, landed: bool) void {
    Window.traceVerify(self.hwnd, drawn, tries, landed);
}

/// A renderer-thread stage of a frame on the resize trace (T2577).
pub fn traceStage(self: *Surface, comptime what: []const u8) void {
    Window.traceRenderStage(what, self.hwnd);
}

/// Called by the renderer thread after SwapBuffers to signal that a
/// frame has been presented. Wakes the main thread if it's blocking
/// in handleResize during live resize.
pub fn signalFrameDrawn(self: *Surface, width: u32, height: u32) void {
    // T2621: on the window presenter path this frame was only PUBLISHED. It
    // reaches the screen when the presenter composes it into the pane's
    // rectangle and swaps, and the presenter reports it then
    // (`markFrameShown`). Reporting it here ended the layout pass's wait on a
    // frame nobody had shown yet, at a geometry the presenter had not seen.
    if (self.present_link != null) return;
    // `GHOZTTY_PRESENT_LAG_MS` (T1035): stand in for a throttled compositor,
    // so the resize wait has to be WOKEN by this signal rather than finding
    // the frame already there. Zero, and therefore free, outside a harness.
    const lag = self.present_lag_ms;
    if (lag != 0) presentLagSleep(lag);
    self.markFrameShown(width, height);
}

/// Record that a frame at `width` x `height` is on screen, and wake a layout
/// pass waiting for one. The renderer calls it after its own swap
/// (`signalFrameDrawn`); on the window presenter path the presenter thread
/// calls it after the swap that composed the pane (T2621).
pub fn markFrameShown(self: *Surface, width: u32, height: u32) void {
    // Ordered before the event for the same reason `has_presented_frame` is:
    // a thread the event wakes must never read a size older than the frame it
    // was woken for (T1476).
    self.presented_size.store(resize_paint.packSize(width, height), .release);
    _ = self.present_seq.fetchAdd(1, .release);
    if (comptime frame_pacing_enabled) self.frame_pacing_probe.record();
    // Ordered before the event: a thread woken by the event must never see
    // "no frame yet" for a frame that has already been presented (T1031).
    // Load-then-store so the steady state is a relaxed read rather than a
    // cross-thread write on every frame — this runs at the display rate.
    if (!self.has_presented_frame.load(.monotonic)) {
        self.has_presented_frame.store(true, .release);
    }
    if (self.frame_event) |event| {
        _ = w32.SetEvent(event);
    }
}

/// Whether this build measures frame pacing at all (T1737): the same gate as
/// the `frame-pacing` IPC action that reads it.
pub const frame_pacing_enabled = build_config.is_debug;

/// The per-pane frame-interval probe (T1737). Written by whichever thread
/// reports the frame shown (the renderer, or the window presenter), read by
/// the GUI thread answering `frame-pacing`; a mutex rather than atomics
/// because a summary has to see one consistent ring, and this exists only in
/// debug builds.
pub const FramePacingProbe = if (frame_pacing_enabled) struct {
    mutex: std.Thread.Mutex = .{},
    recorder: frame_pacing.Recorder = .{},
    /// The monotonic origin timestamps are measured from (QPC underneath).
    epoch: ?std.time.Instant = null,
    /// `snap_started` when the probe was last reset, so a reading can say how
    /// many thumbnail captures this pane's renderer started over the same
    /// window (T2930: started, since a capture commits after its cost).
    snap_started_at_reset: u32 = 0,

    fn record(self: *@This()) void {
        const now = std.time.Instant.now() catch return;
        self.mutex.lock();
        defer self.mutex.unlock();
        const epoch = self.epoch orelse blk: {
            self.epoch = now;
            break :blk now;
        };
        self.recorder.record(now.since(epoch));
    }
} else struct {};

/// GUI thread (T1737): forget every frame measured so far, and note the
/// capture count the next reading is relative to.
pub fn framePacingReset(self: *Surface) void {
    if (comptime !frame_pacing_enabled) return;
    const started = self.snap_started.load(.monotonic);
    const p = &self.frame_pacing_probe;
    p.mutex.lock();
    defer p.mutex.unlock();
    p.recorder.reset();
    p.snap_started_at_reset = started;
}

pub const FramePacingReading = struct {
    summary: frame_pacing.Summary,
    /// Thumbnail captures this pane's renderer started since the reset.
    captures: u32,
};

/// GUI thread (T1737): the frame intervals since the last reset.
pub fn framePacingRead(self: *Surface) FramePacingReading {
    if (comptime !frame_pacing_enabled) return .{ .summary = .{}, .captures = 0 };
    const started = self.snap_started.load(.monotonic);
    const p = &self.frame_pacing_probe;
    p.mutex.lock();
    defer p.mutex.unlock();
    return .{ .summary = p.recorder.summary(), .captures = started -% p.snap_started_at_reset };
}

/// Hold the frame signal back `ms` milliseconds, and actually that long
/// (T2503). `Sleep` rounds up to the system timer tick, ~15.6 ms on a process
/// that has not asked for a finer one, so the 8 ms lag the harnesses set came
/// out as 12 or 27 ms depending on where the tick fell: past the 16 ms frame
/// budget about half the time, decided by timer phase rather than by anything
/// the renderer did. A layered pane's slightly slower placement moved that
/// phase and read as a pane that fell behind the drag. A high-resolution
/// waitable timer keeps the lag the length the knob says. Harness-only path.
pub fn presentLagSleep(ms: u8) void {
    const ns = @as(u64, ms) * std.time.ns_per_ms;
    const timer = w32.CreateWaitableTimerExW(
        null,
        null,
        w32.CREATE_WAITABLE_TIMER_HIGH_RESOLUTION,
        w32.TIMER_ALL_ACCESS,
    ) orelse return std.Thread.sleep(ns);
    defer _ = w32.CloseHandle(timer);
    // Relative due time, in 100 ns units.
    const due: i64 = -@as(i64, @intCast(ns / 100));
    if (w32.SetWaitableTimer(timer, &due, 0, null, null, 0) == 0) return std.Thread.sleep(ns);
    _ = w32.WaitForSingleObject(timer, w32.INFINITE);
}

/// Raise or clear the pane's bell mark, telling the window (sidebar dot, title
/// glyph) only when it moved.
pub fn setBell(self: *Surface, on: bool) void {
    if (self.bell == on) return;
    self.bell = on;
    self.parent_window.onPaneBellChanged();
}

/// `lParam` of the WM_KILLFOCUS a new pane posts itself when it starts without
/// focus (T1951). A real WM_KILLFOCUS carries 0 there.
pub const initial_unfocus_tag: isize = 0x1951;

/// Handle WM_SETFOCUS / WM_KILLFOCUS.
pub fn handleFocus(self: *Surface, focused: bool) void {
    // Mac unsets the bell when the surface gains focus.
    if (focused) self.setBell(false);
    // Focus changes are the other end of a lone Alt: alt+tab takes the alt
    // DOWN here and delivers its UP somewhere else, and the menu must not
    // open when focus comes back (T190). Cleared on both edges, and before
    // the readiness guard so it can never get stuck armed.
    self.alt_menu_armed = false;

    if (!self.core_surface_ready) return;
    // Drop any buffered high surrogate and pending dead key on focus loss —
    // otherwise they would combine with the next character when focus returns.
    if (!focused) {
        self.high_surrogate = 0;
        // Composition messages follow keyboard focus, so a split losing
        // focus mid-composition never gets its own WM_IME_ENDCOMPOSITION.
        // Cancel the composition and clear its inline preedit now.
        if (self.ime_composing) {
            self.ime_composing = false;
            if (self.hwnd) |hwnd| {
                if (w32.ImmGetContext(hwnd)) |himc| {
                    defer _ = w32.ImmReleaseContext(hwnd, himc);
                    _ = w32.ImmNotifyIME(himc, w32.NI_COMPOSITIONSTR, w32.CPS_CANCEL, 0);
                }
            }
            self.core_surface.preeditCallback(null) catch {};
        }
        // Drain any pending dead-key state so an unfinished compose
        // doesn't bleed into the next focused surface or another app.
        var ks: [256]u8 = undefined;
        if (w32.GetKeyboardState(&ks) != 0) {
            var buf: [4]u16 = undefined;
            // 0x39 is the standard scancode for VK_SPACE on all layouts.
            _ = w32.ToUnicode(@intCast(w32.VK_SPACE), 0x39, &ks, &buf, buf.len, 0);
            _ = w32.ToUnicode(@intCast(w32.VK_SPACE), 0x39, &ks, &buf, buf.len, 0);
        }
    }
    self.core_surface.focusCallback(focused) catch |err| {
        log.err("focus callback error: {}", .{err});
    };
}

/// Get the current keyboard modifier state from Win32.
/// Live modifier state, read from the thread's input queue. Public because a
/// pane is not the only thing that answers a keystroke: `Window.wndProc` reads
/// it for the window-scoped chords (T746), and two readers of the same fact
/// spelled two ways is how the sides bits would quietly diverge.
pub fn getModifiers() input.Mods {
    var mods: input.Mods = .{};

    // GetKeyState returns a value where the high bit indicates the key
    // is currently down.
    if (w32.GetKeyState(@as(i32, w32.VK_SHIFT)) < 0) {
        mods.shift = true;
        // Determine which shift key is pressed
        if (w32.GetKeyState(@as(i32, w32.VK_RSHIFT)) < 0) {
            mods.sides.shift = .right;
        }
    }
    if (w32.GetKeyState(@as(i32, w32.VK_CONTROL)) < 0) {
        mods.ctrl = true;
        if (w32.GetKeyState(@as(i32, w32.VK_RCONTROL)) < 0) {
            mods.sides.ctrl = .right;
        }
    }
    if (w32.GetKeyState(@as(i32, w32.VK_MENU)) < 0) {
        mods.alt = true;
        if (w32.GetKeyState(@as(i32, w32.VK_RMENU)) < 0) {
            mods.sides.alt = .right;
        }
    }

    // Check super (Windows key)
    if (w32.GetKeyState(@as(i32, w32.VK_LWIN)) < 0 or
        w32.GetKeyState(@as(i32, w32.VK_RWIN)) < 0)
    {
        mods.super = true;
        if (w32.GetKeyState(@as(i32, w32.VK_RWIN)) < 0) {
            mods.sides.super = .right;
        }
    }

    // Lock keys (low bit indicates toggle state)
    if (w32.GetKeyState(@as(i32, w32.VK_CAPITAL)) & 1 != 0) {
        mods.caps_lock = true;
    }
    if (w32.GetKeyState(@as(i32, w32.VK_NUMLOCK)) & 1 != 0) {
        mods.num_lock = true;
    }

    return mods;
}

/// True for VKs that on their own never produce a character (Shift, Ctrl,
/// Alt, Win, lock keys). Calling ToUnicode for these is wasted at best and
/// can perturb the kernel's per-thread keyboard state at worst (in
/// particular, ToUnicode buffers any pending dead key into kernel state
/// even when the result is unused).
fn isModifierVk(vk: u16) bool {
    return switch (vk) {
        w32.VK_SHIFT,
        w32.VK_LSHIFT,
        w32.VK_RSHIFT,
        w32.VK_CONTROL,
        w32.VK_LCONTROL,
        w32.VK_RCONTROL,
        w32.VK_MENU,
        w32.VK_LMENU,
        w32.VK_RMENU,
        w32.VK_LWIN,
        w32.VK_RWIN,
        w32.VK_CAPITAL,
        w32.VK_NUMLOCK,
        w32.VK_SCROLL,
        => true,
        else => false,
    };
}

/// Map a Win32 virtual key code to a Ghostty input.Key.
fn mapVirtualKey(vk: u16, extended: bool) input.Key {
    return switch (vk) {
        // Letter keys (A-Z: 0x41-0x5A)
        0x41 => .key_a,
        0x42 => .key_b,
        0x43 => .key_c,
        0x44 => .key_d,
        0x45 => .key_e,
        0x46 => .key_f,
        0x47 => .key_g,
        0x48 => .key_h,
        0x49 => .key_i,
        0x4A => .key_j,
        0x4B => .key_k,
        0x4C => .key_l,
        0x4D => .key_m,
        0x4E => .key_n,
        0x4F => .key_o,
        0x50 => .key_p,
        0x51 => .key_q,
        0x52 => .key_r,
        0x53 => .key_s,
        0x54 => .key_t,
        0x55 => .key_u,
        0x56 => .key_v,
        0x57 => .key_w,
        0x58 => .key_x,
        0x59 => .key_y,
        0x5A => .key_z,

        // Number keys (0-9: 0x30-0x39)
        0x30 => .digit_0,
        0x31 => .digit_1,
        0x32 => .digit_2,
        0x33 => .digit_3,
        0x34 => .digit_4,
        0x35 => .digit_5,
        0x36 => .digit_6,
        0x37 => .digit_7,
        0x38 => .digit_8,
        0x39 => .digit_9,

        // Function keys
        w32.VK_F1 => .f1,
        w32.VK_F2 => .f2,
        w32.VK_F3 => .f3,
        w32.VK_F4 => .f4,
        w32.VK_F5 => .f5,
        w32.VK_F6 => .f6,
        w32.VK_F7 => .f7,
        w32.VK_F8 => .f8,
        w32.VK_F9 => .f9,
        w32.VK_F10 => .f10,
        w32.VK_F11 => .f11,
        w32.VK_F12 => .f12,
        w32.VK_F13 => .f13,
        w32.VK_F14 => .f14,
        w32.VK_F15 => .f15,
        w32.VK_F16 => .f16,
        w32.VK_F17 => .f17,
        w32.VK_F18 => .f18,
        w32.VK_F19 => .f19,
        w32.VK_F20 => .f20,
        w32.VK_F21 => .f21,
        w32.VK_F22 => .f22,
        w32.VK_F23 => .f23,
        w32.VK_F24 => .f24,

        // Navigation / editing keys
        w32.VK_RETURN => if (extended) .numpad_enter else .enter,
        w32.VK_BACK => .backspace,
        w32.VK_TAB => .tab,
        w32.VK_ESCAPE => .escape,
        w32.VK_SPACE => .space,
        w32.VK_PRIOR => .page_up,
        w32.VK_NEXT => .page_down,
        w32.VK_END => .end,
        w32.VK_HOME => .home,
        w32.VK_LEFT => .arrow_left,
        w32.VK_UP => .arrow_up,
        w32.VK_RIGHT => .arrow_right,
        w32.VK_DOWN => .arrow_down,
        w32.VK_INSERT => .insert,
        w32.VK_DELETE => .delete,

        // Modifier keys
        w32.VK_LSHIFT => .shift_left,
        w32.VK_RSHIFT => .shift_right,
        w32.VK_LCONTROL => .control_left,
        w32.VK_RCONTROL => .control_right,
        w32.VK_LMENU => .alt_left,
        w32.VK_RMENU => .alt_right,
        w32.VK_LWIN => .meta_left,
        w32.VK_RWIN => .meta_right,
        w32.VK_SHIFT => if (extended) .shift_right else .shift_left,
        w32.VK_CONTROL => if (extended) .control_right else .control_left,
        w32.VK_MENU => if (extended) .alt_right else .alt_left,

        // Lock keys
        w32.VK_CAPITAL => .caps_lock,
        w32.VK_NUMLOCK => .num_lock,
        w32.VK_SCROLL => .scroll_lock,

        // OEM keys (US keyboard layout)
        w32.VK_OEM_1 => .semicolon,
        w32.VK_OEM_PLUS => .equal,
        w32.VK_OEM_COMMA => .comma,
        w32.VK_OEM_MINUS => .minus,
        w32.VK_OEM_PERIOD => .period,
        w32.VK_OEM_2 => .slash,
        w32.VK_OEM_3 => .backquote,
        w32.VK_OEM_4 => .bracket_left,
        w32.VK_OEM_5 => .backslash,
        w32.VK_OEM_6 => .bracket_right,
        w32.VK_OEM_7 => .quote,

        // Numpad keys
        w32.VK_NUMPAD0 => .numpad_0,
        w32.VK_NUMPAD1 => .numpad_1,
        w32.VK_NUMPAD2 => .numpad_2,
        w32.VK_NUMPAD3 => .numpad_3,
        w32.VK_NUMPAD4 => .numpad_4,
        w32.VK_NUMPAD5 => .numpad_5,
        w32.VK_NUMPAD6 => .numpad_6,
        w32.VK_NUMPAD7 => .numpad_7,
        w32.VK_NUMPAD8 => .numpad_8,
        w32.VK_NUMPAD9 => .numpad_9,
        w32.VK_MULTIPLY => .numpad_multiply,
        w32.VK_ADD => .numpad_add,
        w32.VK_SEPARATOR => .numpad_separator,
        w32.VK_SUBTRACT => .numpad_subtract,
        w32.VK_DECIMAL => .numpad_decimal,
        w32.VK_DIVIDE => .numpad_divide,

        // Misc
        w32.VK_APPS => .context_menu,
        w32.VK_PAUSE => .pause,

        else => .unidentified,
    };
}

/// Return a pointer to the core terminal surface.
pub fn core(self: *Surface) *CoreSurface {
    return &self.core_surface;
}

/// Returns the remote-machine backend for this surface, or null for a local
/// ConPTY surface (remote-machines design §3.2). `CoreSurface.init` calls
/// this at the single backend-construction site to decide between the
/// `.remote` and `.exec` backends. The connection is borrowed (owned by the
/// parent Window); the cwd/shell slices are borrowed for the duration of
/// the construction call only (`termio.Remote.init` dupes them).
pub fn remoteBackend(self: *Surface) ?CoreSurface.RemoteBackend {
    const conn = self.remote_conn orelse return null;
    return .{
        .connection = conn,
        // Non-null ⇒ ATTACH to this restored session (T89f2); null ⇒ OPEN a
        // fresh one (the T20 new-window / T89d new-pane path). Borrowed for
        // this construction call only (termio.Remote.init dupes it).
        .session_id = self.remote_session_id,
        // LOCAL agent (T89d): inject ghoztty shell integration + per-pane
        // GHOSTTY_* env, pin the session (survives the viewer quitting). The
        // core keys pinned/local/tty-reporting off this flag; a cross-machine
        // window leaves it false (a macOS/other-OS resources path is
        // meaningless there).
        .local_shell_integration = self.remote_is_local_agent,
        // Empty ⇒ null so a stray empty string never forwards a cwd/shell.
        .working_directory = if (self.remote_working_directory) |w|
            (if (w.len > 0) w else null)
        else
            null,
        .shell = if (self.remote_shell) |s|
            (if (s.len > 0) s else null)
        else
            null,
        // WP-D3 (T109). An empty snapshot is treated as none: `termio.Remote`
        // only honors an offset that comes WITH a screen to paint, and passing
        // a bare offset would attach past content nothing ever drew.
        .restore_snapshot = if (self.remote_restore_snapshot) |s|
            (if (s.len > 0) s else null)
        else
            null,
        .restore_offset = self.remote_restore_offset,
        // T422: the restore already put this pane's sticky banner back, so a
        // dead-tombstone ATTACH keeps the notice to its in-stream copy.
        .pane_banner_restored = self.remote_pane_banner_restored,
        // T1687: see `remote_session_restored_elsewhere`.
        .session_restored_elsewhere = self.remote_session_restored_elsewhere,
        // T468: the keep-alive invocation of `--command`, for the LOCAL agent
        // only. An empty argv is treated as none — an OPEN carrying a zero-arg
        // argv would leave the agent nothing to exec at all.
        .command_argv = if (self.remote_is_local_agent)
            (if (self.remote_command_argv) |a| (if (a.len > 0) a else null) else null)
        else
            null,
    };
}

/// Return a reference to the App for use by core code.
pub fn rtApp(self: *Surface) *App {
    return self.app;
}
