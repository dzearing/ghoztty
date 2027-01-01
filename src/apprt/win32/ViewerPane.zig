//! A viewer pane: a split-tree leaf that renders CONTENT (a markdown/text
//! file or a website) instead of a terminal. docs/claude/viewers.md's "Viewer Panes"
//! section is the cross-platform contract; this is the win32 half.
//!
//! **The host floor (T373).** The pane owns a `GhozttyViewer` child window and,
//! inside it, an `ICoreWebView2Controller` created asynchronously on the app's
//! ONE shared environment (`webview2.Host`, T372). What lands here is
//! everything that makes a viewer a normal split-tree citizen — bounds,
//! visibility, DPI, focus, dark mode, teardown — plus the native error card it
//! shows when there is no runtime to host. Navigation, the file/web modes, the
//! resource resolver and the IPC constructor are T374/T375/T90e; nothing
//! constructs a viewer from IPC yet.
//!
//! ## Two windows, one pane
//!
//! The pane's own HWND is a plain child window we paint. WebView2 parents its
//! OWN Chromium child windows inside it and paints those itself, so the pane's
//! painting is only ever seen before the controller is up (a background wash)
//! or when it never comes up (the error card). That split is deliberate: the
//! host window exists from the moment the pane does, so the split tree can lay
//! it out, focus it and close it without ever asking whether a browser process
//! happened to start.
//!
//! ## The async chain, and the pane that dies during it
//!
//! Creation is two asynchronous hops — wait for the shared environment, then
//! wait for the controller — and a pane can be closed in the middle of either.
//! Both hops therefore carry a heap-allocated `Pending` token rather than the
//! pane pointer: the pane clears `Pending.pane` on the way out, so a callback
//! that arrives after the pane is gone finds a null and cleans up instead of
//! writing into freed memory. This is the same hazard `Host.drain` guards
//! against from the other side, and it is not theoretical: closing a viewer
//! pane in the first second of its life is exactly what a user does when they
//! open one by mistake.
//!
//! ## DPI
//!
//! `ShouldDetectMonitorScaleChanges` is OFF and the pane pushes
//! `RasterizationScale` itself (T90a design §4). The window already tracks its
//! own DPI and lays panes out in physical pixels under per-monitor-v2, and two
//! sources of truth for scale is how a pane ends up rendering at 1.25 inside
//! bounds computed for 1.0. A child window never receives `WM_DPICHANGED` —
//! the top-level window does — so the scale is re-read from the host window on
//! every bounds sync, which a DPI change always causes.
const ViewerPane = @This();

const std = @import("std");
const thread_stack = @import("../../os/thread_stack.zig");
const builtin = @import("builtin");
pub const Allocator = std.mem.Allocator;

const w32 = @import("win32.zig");
const com = @import("com.zig");
const iface = @import("webview2_iface.zig");
const strip_uia_provider = @import("strip_uia_provider.zig");
const viewer_uia_host = @import("viewer_uia_host.zig");
const frame_iface = @import("webview2_frame_iface.zig");
const webview2 = @import("webview2.zig");
const color_math = @import("color_math.zig");
const chrome_theme = @import("chrome_theme.zig");
const type_ramp = @import("type_ramp.zig");
const error_card = @import("viewer_error_card.zig");
const bridge = @import("viewer_bridge.zig");
const content = @import("viewer_content.zig");
const byte_range = @import("viewer_range.zig");
const viewer_watcher = @import("viewer_watcher.zig");
const viewer_accel = @import("viewer_accel.zig");
const window_chord = @import("window_chord.zig");
const window_broadcast = @import("window_broadcast.zig");
const viewer_popup = @import("viewer_popup.zig");
// `inputpkg`, not `input`: `navigateFromAddress` has a parameter named
// `input` and zig refuses the shadow.
const inputpkg = @import("../../input.zig");
const viewer_nav = @import("viewer_nav.zig");
const nav_layout = @import("viewer_nav_layout.zig");
const resize_paint = @import("resize_paint.zig");
const toc_layout = @import("viewer_toc_layout.zig");
const viewer_prefs = @import("viewer_prefs.zig");
const gdiplus_decode = @import("gdiplus_decode.zig");
const view_arg = @import("../../cli/view_arg.zig");
const ViewerNavBar = @import("ViewerNavBar.zig");
const ViewerFindBar = @import("ViewerFindBar.zig");
const viewer_find = @import("viewer_find.zig");
const viewer_worktree = @import("viewer_worktree.zig");
const git_run = @import("git_run.zig");
const ViewerDiffProbe = @import("ViewerDiffProbe.zig");
const ViewerImageDecode = @import("ViewerImageDecode.zig");
const ViewerDocumentRead = @import("ViewerDocumentRead.zig");
const ViewerResourceServe = @import("ViewerResourceServe.zig");
const worker_handoff = @import("worker_handoff.zig");
const viewer_document = @import("viewer_document.zig");
const viewer_scratch = @import("viewer_scratch.zig");
const viewer_diff = @import("viewer_diff.zig");
const hidden_poll = @import("hidden_poll.zig");
const reload_gate = @import("reload_gate.zig");
const viewer_suspend = @import("viewer_suspend.zig");
const viewer_process = @import("viewer_process.zig");
const viewer_crash_probe = @import("viewer_crash_probe.zig");
const viewer_image = @import("viewer_image.zig");
const build_config = @import("../../build_config.zig");
const ViewerTOCPanel = @import("ViewerTOCPanel.zig");
const file_tree = @import("viewer_file_tree.zig");
const internal_os = @import("../../os/main.zig");
const pane_id_mod = @import("../ipc/pane_id.zig");
const banner_link = @import("banner_link.zig");
const clipboard_open = @import("clipboard_open.zig");
const image_copy = @import("image_copy.zig");
const image_clipboard = @import("image_clipboard.zig");
const utf16_text = @import("utf16_text.zig");
const DimOverlay = @import("DimOverlay.zig").DimOverlay;
const PaneView = @import("PaneView.zig");
const chrome_comp = @import("chrome_comp.zig");
const comp_tree = @import("../../renderer/comp_tree.zig");
const viewer_comp = @import("viewer_comp.zig");
const viewer_band_comp = @import("viewer_band_comp.zig");
const commit_coherence = @import("commit_coherence.zig");
const viewer_fade_park = @import("viewer_fade_park.zig");
const viewer_controller_hold = @import("viewer_controller_hold.zig");
const viewer_reveal_wait = @import("viewer_reveal_wait.zig");
const viewer_cards_comp = @import("viewer_cards_comp.zig");
const comp_drag = @import("comp_drag.zig");
const Window = @import("Window.zig");
const hero_snap_schedule = @import("hero_snap_schedule.zig");
const viewer_glass = @import("viewer_glass.zig");
const pane_elevation = @import("pane_elevation.zig");
const sheet_workers = @import("sheet_workers.zig");
const PaneDesk = @import("PaneDesk.zig");
const Dib32 = @import("dib32.zig");
const gl_comp_present = @import("../../renderer/gl_comp_present.zig");

pub const log = std.log.scoped(.viewer_pane);

// -------------------------------------------------------------------------
// Split modules (T1775)
// -------------------------------------------------------------------------
//
// This file is the pane: its state, construction, and window procedure.
// The planes below used to live inline here; each is imported back as
// method-call aliases so every `self.f(x)` call site reads as it always
// did. The aliases are the planes' public surface: a function the pane
// calls is a function a plane promised, listed here in one place.

const pane_links = @import("viewer_pane_links.zig");
const handoff_profile = @import("handoff_profile.zig");
pub const NavigationStartingHandler = pane_links.NavigationStartingHandler;
pub const onNavigationStarting = pane_links.onNavigationStarting;
pub const sourceUtf8 = pane_links.sourceUtf8;
pub const routeLivePageLink = pane_links.routeLivePageLink;
pub const navKind = pane_links.navKind;
pub const openRelativeLink = pane_links.openRelativeLink;
pub const dispatchFileLink = pane_links.dispatchFileLink;
pub const openLinkedViewerSplit = pane_links.openLinkedViewerSplit;
pub const focusLinkTarget = pane_links.focusLinkTarget;
pub const openExternal = pane_links.openExternal;
pub const shellOpen = pane_links.shellOpen;
pub const armLinkMenu = pane_links.armLinkMenu;
pub const resolveViewerRelative = pane_links.resolveViewerRelative;
pub const resolvePageRelative = pane_links.resolvePageRelative;
pub const showLinkMenu = pane_links.showLinkMenu;
pub const performLinkMenuAction = pane_links.performLinkMenuAction;
pub const shellExecuteArgs = pane_links.shellExecuteArgs;
pub const subscribeNavigationStarting = pane_links.subscribeNavigationStarting;

// (end of split modules)

/// Window class for a viewer pane's host window. Registered once by
/// `App.init`; the name is what an acceptance script keys off to tell a viewer
/// pane from a terminal one.
pub const CLASS_NAME = std.unicode.utf8ToUtf16LeStringLiteral("GhozttyViewer");

/// The watcher thread's "your file changed" post (T391).
///
/// `WM_APP` numbers are per-window-class, and this one is delivered to a
/// `GhozttyViewer` host window, whose `wndProc` is the one below — it cannot
/// collide with `App.zig`'s assignments. The number is nonetheless taken clear
/// of that list so a post that lands on the wrong window is obviously wrong
/// rather than plausibly right.
pub const WM_APP_VIEWER_RELOAD: u32 = w32.WM_APP + 20;

/// An app keybind chord the accelerator handler matched (T394), re-posted so
/// the ACTION runs from the message loop rather than from inside the
/// controller's own event callback — `close_surface` tears the controller
/// down, and WebView2 must never be closed from within its own handler. The
/// browser process is synchronously blocked during the `Invoke`, so the
/// handler only decides `Handled` and posts; wparam carries the vkey (low
/// word) and the extended bit (bit 16), lparam the `input.Mods` bits.
pub const WM_APP_VIEWER_ACCEL: u32 = w32.WM_APP + 21;

/// Put the caret in this pane's address field, posted rather than called
/// (T396 "Viewer: Open Browser Pane"): the split that just created the pane
/// queued a deferred SetFocus at it (T48), and a synchronous
/// `focusAddressBar` would be stolen by that queued focus a moment later.
/// Posting orders the caret behind it.
pub const WM_APP_VIEWER_FOCUS_ADDRESS: u32 = w32.WM_APP + 22;

/// (WM_APP + 23 was the worktree probe's answer and + 24 the feedback
/// sender's, both deleted with the feedback composer in T3962. Left unreused so
/// a stray post from an older build cannot be mistaken for a live one.)

/// The diff worker's "git has answered" post (T463). A listing is several
/// process spawns and a patch is one more, so only the RESULT lands here, on
/// the GUI thread, where it can be pushed into the page.
pub const WM_APP_VIEWER_DIFF: u32 = w32.WM_APP + 26;

/// The page called `window.close()` (T163) — Mac's `webViewDidClose`. Posted
/// rather than acted on for exactly the reason `WM_APP_VIEWER_ACCEL` is:
/// closing the pane destroys the controller, and a controller must never be
/// torn down from inside its own event callback (the browser process is
/// synchronously blocked for the length of the `Invoke`).
pub const WM_APP_VIEWER_CLOSE: u32 = w32.WM_APP + 25;

/// A right-click landed on a link in the page and the menu is owed (T826),
/// posted rather than tracked inside the message handler for the reason
/// `WM_APP_VIEWER_ACCEL` and `WM_APP_VIEWER_CLOSE` are: `TrackPopupMenuEx` runs
/// its own modal message loop, and doing that from inside a WebView2 `Invoke`
/// would hold the browser process blocked for as long as the menu is open. The
/// target itself is parked on the pane (`link_menu_target`) rather than carried
/// in `wparam`, so its ownership is the pane's and a pane that goes away with a
/// menu post still in flight frees it.
pub const WM_APP_VIEWER_LINK_MENU: u32 = w32.WM_APP + 27;

/// Keyboard focus went INTO the page (T1809): WebView2's `GotFocus`. A click
/// on web content gives focus to Chromium's own child window, so the host
/// never sees a `WM_SETFOCUS` and the pane never became the tab's active pane
/// — the tab kept the old pane's title and the old pane stayed undimmed while
/// the user worked in the viewer. Posted rather than handled inside the
/// `Invoke`, for the reason `WM_APP_VIEWER_ACCEL` is: the handler re-places
/// every overlay the window owns, and the browser is blocked on our return.
/// +39: every lower WM_APP slot is taken somewhere in the app.
pub const WM_APP_VIEWER_GOT_FOCUS: u32 = w32.WM_APP + 39;

/// A process the page runs in died or hung (T3107): WebView2's
/// `ProcessFailed`, with the `viewer_process.Action` in `wparam`. Posted for
/// the reason `WM_APP_VIEWER_GOT_FOCUS` is - giving up on the page closes the
/// controller, which must not happen under the controller's own `Invoke`.
pub const WM_APP_VIEWER_PROCESS_FAILED: u32 = w32.WM_APP + 46;

/// "Start your web view now, if anyone can see you" (T3036), posted by
/// `startWhenShown`. A pane is built visible and only hidden by whatever runs
/// after it - session restore adds every tab in turn, activating each, so every
/// tab but the last is born shown and hidden a moment later. One message-loop
/// hop lets that settle: a pane still visible when this arrives starts, and a
/// pane hidden by then waits for its first `setVisible(true)`.
pub const WM_APP_VIEWER_START: u32 = w32.WM_APP + 47;

/// "Rebuild your web view on the other hosting path" (T4099): the page's
/// scroll offset has been read (or could not be), so the controller can go.
/// Posted from that read's completion, never torn down under its `Invoke`.
pub const WM_APP_VIEWER_REHOST: u32 = w32.WM_APP + 53;

/// The image decode worker finished (T3043): a HEIC/TIFF the `wic` route
/// decoded off the GUI thread is ready to hand to its parked request.
pub const WM_APP_VIEWER_IMAGE: u32 = w32.WM_APP + 49;

/// The document read worker finished (T3224): a markdown or code file read and
/// escaped off the GUI thread is ready to hand to the page.
pub const WM_APP_VIEWER_DOCUMENT: u32 = w32.WM_APP + 50;

/// The resource worker answered one or more requests (T3245): files the
/// template or a rendered page asked for, resolved and read off the GUI thread,
/// ready to hand to their parked requests.
pub const WM_APP_VIEWER_RESOURCE: u32 = w32.WM_APP + 51;

/// The debounce timer's id, in the host window's own timer space.
const reload_timer_id: usize = 1;

/// (Timer id 2 was the nav chrome's cursor poll, deleted with the hover peek
/// in T1185; 3 was the feedback composer's close-after-confirmation timer and
/// 5 the worktree re-resolve poll, both deleted with the composer in T3962.
/// Left unreused so a stray WM_TIMER from an older build cannot be mistaken
/// for a live one.)

/// The working-tree poll's timer id, in the host window's own timer space
/// (T463).
const diff_timer_id: usize = 4;

/// The hidden-page suspend timer's id (T3035). One-shot.
const suspend_timer_id: usize = 6;

/// The unresponsive-page grace timer's id (T3147). One-shot.
const hang_timer_id: usize = 7;

/// How often a `git-status:` pane re-checks the working tree, matching Mac's
/// `diffRefreshInterval`.
///
/// A poll rather than a file watcher, because the thing being watched is a
/// whole REPOSITORY: a watcher would have to cover every tracked file, the
/// index and HEAD, and would still miss a `git add` performed in another
/// checkout of the same repo. The page is only redrawn when the file list
/// actually moved, so an idle pane costs one `git diff` and no repaint.
const diff_poll_ms: u32 = 2000;

/// How long the pane waits for the writes to stop before re-reading, matching
/// Mac's 0.1s (`ViewerView.scheduleReload`). An editor's save is several
/// notifications inside a few milliseconds — a truncate, a write, a rename —
/// and re-rendering on the first of them shows the reader a half-written file.
const reload_debounce_ms: u32 = 100;

/// One heading the page reported, with its strings owned by the pane.
/// `viewer_bridge.Heading` is the same thing borrowed from a parse arena; this
/// is the copy that outlives it.
pub const Heading = struct {
    id: []u8,
    text: []u8,
    level: u8,
};

/// How far along the two-hop creation chain this pane is.
pub const State = enum {
    /// No host window yet, or one that has not been asked to start.
    idle,
    /// Waiting on the shared `ICoreWebView2Environment`.
    waiting_env,
    /// The environment is up; waiting on this pane's controller.
    creating,
    /// A live controller, sized and visible.
    ready,
    /// No content will appear; the pane paints the error card.
    failed,
};

/// The child window hosting this viewer's content.
hwnd: ?w32.HWND = null,

/// Owning window. Set at construction, like `Surface.parent_window`.
///
/// Deliberately NOT read by anything on the WebView2 or painting paths: the
/// colors and the scale are copied onto the pane at construction instead, so
/// the host floor can be driven in a unit test against a bare parent HWND
/// without standing up an `App` and a `Window` first.
parent_window: *Window = undefined,

/// This pane's stable, ghoztty-owned identity (T113 contract). Generated at
/// construction so `+list --json` and `--target=<id>` work for viewer panes
/// exactly as they do for terminals.
pane_id: pane_id_mod.Buf = undefined,

/// Current title (file basename, or the document title in web mode). Owned;
/// freed in `deinit`.
title: ?[:0]u8 = null,

/// Where this pane currently IS. docs/claude/viewers.md: `+list --json`'s `url` reports
/// the current location, not the one the pane was opened with. Owned.
location: ?[:0]u8 = null,

/// Where this pane was ORIGINALLY opened, which "home" returns to and which
/// the session manifest persists separately from `location`. Owned.
home_location: ?[:0]u8 = null,

/// The directory this pane was opened FROM — `--working-directory`, which the
/// CLI seeds with the caller's cwd for every `--view=` open
/// (`cli/split.zig:seedViewWorkingDirectory`). Owned; null when nothing said.
///
/// The fallback directory for a pane whose location names no directory of its
/// own, a website or a blank page (a `git-status:` pane runs git against it),
/// so it can never be re-derived later. The manifest persists it (P12) for the same
/// reason it persists `home_location` — a value that cannot be recomputed is
/// exactly the kind that has to be written down.
origin_directory: ?[]u8 = null,

/// Which renderer `location` gets (T90e). Derived from the location on every
/// `navigate`, because a pane can move between a file and the web.
mode: content.Mode = .web,

/// The filesystem path `location` names, for the two file modes; null in web
/// mode. Owned, and kept separately from `location` because the two differ
/// whenever the location is a `file://` URL.
file_path: ?[]u8 = null,

/// The zoom state of an image pane (T1183). Meaningless in every other mode
/// and reset by every navigation into image mode.
///
/// The pane holds this rather than the page because the RULES are
/// `viewer_image.Geometry`'s: the page measures and gestures, this side
/// decides, and one owner of the number is what keeps a resize mid-pinch from
/// producing two answers. `image_fitting` is what makes a divider drag re-fit —
/// and what any deliberate zoom clears, so a pane the user has zoomed does not
/// snap back when the split moves.
image_zoom: f64 = 1,
image_fitting: bool = true,
image_geometry: viewer_image.Geometry = .{},
/// The picture a live reload (a save, `+reload`, Ctrl+R) is replacing, until
/// the new one has decoded (T3532). A same-size answer keeps its zoom and the
/// page keeps its scroll (`viewer_image.keptZoom`, the Mac's
/// `reloadFromDisk`); null for a fresh open or a navigation, which fit.
image_previous: ?viewer_image.Previous = null,
/// Bumped on every (re)load so the page's `<img>` src changes. An `<img>`
/// pointed at a `src` it already has does not go back to the network, however
/// hard the response says not to cache — which would make `+reload` on an
/// image do nothing at all.
image_revision: u64 = 0,
/// How the picture's bytes reach the page (T1234): the file itself, or pixels
/// decoded here for a format Chromium cannot draw. Set from the extension on
/// open; moved to `.wic` once if the page fails a `.browser` picture.
image_route: viewer_image.Route = .browser,
/// The error card's title when the last serve could not produce a picture
/// for a reason more specific than "cannot display" — a missing codec. Static
/// text, never freed.
image_failure: ?[]const u8 = null,

/// The `wic` route's decoder (T3043): the worker that turns a HEIC/TIFF into
/// the `.bmp` the page draws, off the GUI thread. Built with the pane's other
/// workers once it has a host window; a request made before then is decoded
/// inline.
image_decode: ?ViewerImageDecode = null,

/// The markdown/code document reader (T3224): reads, validates and escapes the
/// viewed file off the GUI thread. Built with the pane's other workers once it
/// has a host window; a render asked for before then reads inline.
document_read: ?ViewerDocumentRead = null,
/// The resource request worker (T3245): every file the page asks for is
/// resolved and read on it, the request parked on its deferral meanwhile.
resource_serve: ?ViewerResourceServe = null,
/// Bumped by every render request and every change of destination. A read
/// whose generation is no longer this one is dropped on completion, so an old
/// read never paints over a newer one or reaches a page that replaced it.
document_generation: u64 = 0,
/// The generation whose read last reached the page (script or error card).
/// Equal to `document_generation` once the newest render has landed, which is
/// what a caller that needs the document ON the page waits for.
document_shown: u64 = 0,

/// This pane's scratch folder for large pictures (T3241), mapped to
/// `content.image_scratch_host` before the page's first navigation - a mapping
/// set later never reaches the page already up. The worker stages a decode or
/// a copy here, and the page loads it straight from disk through the browser
/// process, so none of its bytes pass through this one. Made and locked with
/// the mapping (the runtime refuses to map a folder that is not there), and
/// removed with the pane. Null when the runtime cannot map a folder, which
/// leaves every picture on the request path.
image_scratch: ?viewer_scratch.Claim = null,
/// Names the next staged file, so a new one never overwrites a file the page
/// may still be reading.
image_stage_seq: u64 = 0,
/// The staged file the page is showing now. Owned; deleted when the next one
/// is shown, and with the folder when the pane closes.
image_staged: ?[]u8 = null,

/// The bundled viewer assets directory (`…/share/ghostty/viewer`), resolved
/// once when the pane starts. Owned. Null on an installation whose resources
/// cannot be found — the pane then renders nothing and says so, rather than
/// serving the viewed file's directory as if it were the template.
resources_dir: ?[]u8 = null,

/// Mirrors `Surface.visible`: false while the pane's tab is not selected or
/// the window is minimized.
visible: bool = true,

/// Whether the pane currently holds keyboard focus, so a controller that
/// arrives late still lands focus where the user put it.
focused: bool = false,

state: State = .idle,

/// Whether a navigation has COMPLETED at the current location (Mac's
/// `pageLoaded`). Cleared by every `navigate` and set from
/// `onNavigationCompleted`, so it means "there is a document here to act on"
/// rather than "a controller exists". `+reload` reads it to tell a reload from
/// a first load (T390).
page_loaded: bool = false,

/// Counts every callback WebView2 makes into this pane: a navigation
/// completing, a resource being requested, a page message arriving, a popup
/// being offered, a controller being adopted. Nothing reads it in production -
/// it exists so a test's `waitFor` can tell "this pane is still being served,
/// just slowly" from "this pane is wedged" (T1170). A monotonic counter, and
/// deliberately not a timestamp: what matters is that it MOVED.
wait_progress: u64 = 0,

/// Why there will be no content. Set with `.failed`, and the error card's text.
failure: ?webview2.Failure = null,

/// The keyboard (ctrl+plus/minus/0) page-zoom factor for this pane (T161).
/// 1.0 is 100%. In-session only — deliberately NOT persisted, so a restored
/// pane comes back at 100% (Mac's `zoomFactor`, same rule). Independent of
/// pinch / ctrl+wheel, which Chromium tracks itself.
zoom_factor: f64 = 1.0,

/// The live controller, once there is one.
controller: ?*iface.ICoreWebView2Controller = null,

/// T4077 (`GHOZTTY_VIEWER_COMP=1`): the composition side of `controller`
/// when the page is a visual in the window's pane layer rather than the web
/// view's own child window. Null on the HWND-hosted path.
comp_controller: ?*iface.ICoreWebView2CompositionController = null,
/// The pane-layer container the page hangs from (`Host.viewerAdopt`), and
/// the host generation it was made on: a rebuilt host gets a new one and
/// the web view is pointed at it again.
comp_visual: ?chrome_comp.Obj = null,
comp_epoch: u32 = 0,
/// The page gave its container back while its workspace parked (T4425,
/// `parkCompPage`); adopting the window hangs it in the new host.
comp_parked: bool = false,
/// The page stays whole in a cross-fade's leaving layer until it drops
/// (T4624, `viewer_fade_park`): no hide, clip or detach meanwhile.
comp_fading: bool = false,
/// Its workspace parked inside the retained set (T4636, `viewer_warm_park`):
/// the hide skipped the trim and suspend, owed if the workspace is evicted.
warm_park: bool = false,
/// The page's own visual inside `comp_visual` (T4151,
/// `Host.viewerPageVisual`), which the web view hangs from, and where it
/// was last put: at the page's Bounds origin, below the address band.
comp_page_vis: ?chrome_comp.Obj = null,
comp_page_at: ?viewer_comp.Point = null,
/// The page's colour laid behind `comp_page_vis` (T4152): what a page the
/// drag already grew shows past its old edge until the web view catches up.
comp_backdrop: chrome_comp.Backdrop = .{},
/// The pane's card shape in the host's own pixels (T4086), as the window
/// path cuts it into the host's region (`Window.applyCardRegions`): a region
/// does not clip a visual, so the container takes it as its clip.
comp_shape: comp_tree.Shape = .{},
/// The rounded clip object the container - and the band and card mirror
/// riding its offset - are clipped through while the card has corners
/// (`Host.paneClip`). Released with the container.
comp_round: ?chrome_comp.Obj = null,
/// The host window is tracking a leave for the page (`TrackMouseEvent`).
comp_tracking: bool = false,
/// T4079: the page's `CursorChanged` subscription, so a cursor the page
/// changes under a still mouse (a link that appears, a busy state) shows
/// without waiting for the next move.
comp_cursor_handler: ?*CompCursorChangedHandler = null,
/// T4079: the host window's OLE drop target, forwarding drags to the page
/// through `ICoreWebView2CompositionController3` (`comp_v3`).
comp_drop: ?*CompDropTarget = null,
comp_v3: ?*iface.ICoreWebView2CompositionController3 = null,
/// T4079: the touch or pen contact that went down on the page, which keeps
/// going to it when it is dragged out of the page.
comp_pointer: ?u32 = null,
/// T4080: the host's UI Automation root provider (`viewer_uia_host.zig`),
/// made on the first ask on the composition path; detached with the page.
comp_uia_host: ?*viewer_uia_host.Host = null,
/// T4080: the page's provider could not be had (logged once; the host then
/// leaves UIA to DefWindowProc rather than ask again on every query).
comp_uia_warned: bool = false,
/// T4078: the address band as a visual in front of the page's container,
/// placed and committed with it (`viewer_band_comp.zig`). Idle on the HWND
/// path, where `comp_visual` is null.
band: viewer_band_comp.Band = .{},
/// The host is faded for a divider drag (T4074, `setDragFade`): its
/// extended style before, and whether the fade made it layered.
drag_fade: ?struct { ex_style: u32, added_layered: bool } = null,
/// T4084: a mirror of the host's surface in front of the page, showing the
/// viewer's own cards (find, contents) the pane layer would otherwise cover
/// (`viewer_cards_comp.zig`). Idle on the HWND path.
cards: viewer_cards_comp.Cards = .{},
/// T4095: the compact contents card's slide as a visual in front of the
/// page's container, riding its offset and clip (`compSlidePlay`). Up only
/// while a slide runs; idle on the HWND path.
toc_slide: chrome_comp.BandVis = .{},

/// The in-flight async chain's token; see the file header. Non-null from the
/// first `start` until `deinit`, whether or not a hop is outstanding — the
/// pane holds one of its two references for its whole life.
pending: ?*Pending = null,

/// A `start` owed to a pane nobody has seen yet (T3036): set by
/// `startWhenShown`, paid by the first of `WM_APP_VIEWER_START` (while still
/// visible) or `setVisible(true)`, and cleared by whichever pays it. A
/// background-tab viewer that is never shown never costs a renderer process or
/// a page load.
deferred_start: ?DeferredStart = null,

/// The shared environment `start` was handed, kept so a re-host (T4099) can
/// run `start` again.
webview_host: ?*webview2.Host = null,

/// How this pane's current web view was asked for (T4092), so a screen
/// reader starting or stopping later can tell whether it is now on the
/// wrong path (T4099). Null until `start` reaches the choice. The CHOICE,
/// not the outcome: a composition page that fell back to a child window
/// still reads `.composition`, so a setting change cannot rebuild it over
/// and over.
hosting: ?viewer_comp.Hosting = null,

/// A re-host in flight (T4099): the scroll read is out, or its post is.
rehost_pending: bool = false,

/// Where a re-hosted page goes back to (T4099): the address it was showing
/// (owned; used by `applyNavigation` for a page that is not the template)
/// and its scroll offset, put back once the rebuilt page has loaded.
rehost_url: ?[]u8 = null,
rehost_scroll: ?viewer_comp.Scroll = null,

/// Our reference on the `NewWindowRequested` handler, held for the pane's life
/// so the same object can be un-registered — and, more to the point, so there
/// is a named owner for it. The handler holds a token reference of its own,
/// which it gives back when its LAST reference dies (`com.CallbackOwning`), not
/// when this one does.
new_window_handler: ?*NewWindowRequestedHandler = null,

/// Our reference on the `WebMessageReceived` handler, held for the same reason
/// and released the same way (T375).
web_message_handler: ?*WebMessageReceivedHandler = null,

/// Our reference on the `WebResourceRequested` handler (T90e), same rule.
resource_handler: ?*WebResourceRequestedHandler = null,

/// Our reference on the `NavigationCompleted` handler (T90e), same rule.
navigation_handler: ?*NavigationCompletedHandler = null,

/// Our reference on the `NavigationStarting` handler (T392), same rule.
navigation_starting_handler: ?*NavigationStartingHandler = null,

/// Navigations THIS PANE asked for that have not raised their
/// `NavigationStarting` yet (T825).
///
/// WebView2 has no `.linkActivated`, and the nearest thing —
/// `IsUserInitiated` — turns out to mean "not initiated by page script", which
/// a host `Navigate` also is not: it reports TRUE for the pane's own loads.
/// Without this counter the cross-site route cancelled the pane navigating
/// itself to a website, which is every `--view=<url>` there is.
///
/// A counter rather than a flag so two navigations issued back-to-back (a mode
/// change that re-navigates, a reload racing a `+read`) each consume their own
/// event; the failure mode of an over-count is one click that stays in the
/// pane, which is what the pane did before this feature, while an under-count
/// would eject a load the user asked for.
self_nav_pending: u8 = 0,

/// The link a right-click landed on, resolved to what the menu will act on
/// (T826), waiting for `WM_APP_VIEWER_LINK_MENU` to pop the menu one message
/// hop later. Owned by the pane, freed when the menu runs or the pane goes.
/// A second right-click before the first pops replaces it — there is one
/// pointer and one menu.
link_menu_target: ?[]u8 = null,
link_menu_kind: banner_link.Kind = .web,

/// Our reference on the `DocumentTitleChanged` handler (T383), same rule.
title_handler: ?*DocumentTitleChangedHandler = null,

/// Our reference on the `FaviconChanged` handler (T4275), same rule. Null on
/// a runtime without `ICoreWebView2_15`, where the header keeps the glyph.
favicon_handler: ?*FaviconChangedHandler = null,

/// A live page's own `<title>` (a website or a local HTML file), for the pane
/// header (T4275, Mac `ViewerView.pageTitle`). Unlike `title` it is not the
/// pane's sidebar name: a local page keeps its file's name there. Empty while
/// the page has none, and for every template page. A fixed buffer, cut at a
/// UTF-8 boundary: the header ellipsizes long before 255 bytes.
page_title_buf: [255]u8 = undefined,
page_title_len: u8 = 0,

/// A live page's icon for its pane header (T4275, Mac `ViewerView.favicon`):
/// a `favicon_px`-square 32-bit DIB with premultiplied alpha, ready for
/// `AlphaBlend`. Null until the page has one, and for template pages.
favicon: ?w32.HANDLE = null,
favicon_px: i32 = 0,

/// Our reference on the `ProcessFailed` handler (T3107), same rule.
process_failed_handler: ?*ProcessFailedHandler = null,

/// The dead-renderer reloads spent in the last minute (T3107), so a page that
/// kills its renderer on every load is not respawned forever.
process_restarts: viewer_process.Budget = .{},

/// How many times a dead renderer was reloaded, for the live test and the
/// `+list` diagnostics (T3107).
process_reloads: u32 = 0,

/// How many times WebView2 reported the page unresponsive and the pane left
/// it alone as slow rather than dead (T3147), for the live test.
process_hang_reports: u32 = 0,

/// How many times a page that stayed unresponsive past its grace period had
/// its renderer ended so it could be reloaded (T3147), for the live test.
hang_kills: u32 = 0,

/// How long an unresponsive page gets to answer before it is reloaded
/// (T3147). A field only so the live test need not wait half a minute.
hang_grace_ms: u32 = viewer_process.hang_reload_ms,

/// Whether a page reported unresponsive has answered since (T3147).
hang_watch: viewer_process.HangWatch = .{},

/// A dead-renderer reload this pane owes because it was hidden when the
/// renderer died (T3146): paid on show, not on the spot.
process_reload_gate: viewer_process.ReloadGate = .{},

/// How many times this pane rebuilt its web view on a fresh environment
/// after the browser process exited (T3115), for the live test.
browser_restarts: u32 = 0,

/// The `Host.generation` of the environment `env` belongs to (T3115), so a
/// dead browser is reported against the environment that died and not a
/// successor another pane already created.
env_generation: u32 = 0,

/// Our reference on the `AcceleratorKeyPressed` handler (T394), same rule.
accel_handler: ?*AcceleratorKeyPressedHandler = null,

/// Our reference on the controller's `GotFocus` handler (T1809), same rule.
got_focus_handler: ?*GotFocusHandler = null,

/// Our reference on the `WindowCloseRequested` handler (T163), same rule.
window_close_handler: ?*WindowCloseRequestedHandler = null,

/// The iframe half of the link menu (T928). ONE object of each kind, registered
/// on every frame, rather than one per frame: each holds a token reference and
/// a page that churns ad iframes would otherwise run the token's count up
/// without bound. Same ownership rule as the handlers above.
frame_created_handler: ?*FrameCreatedHandler = null,
child_frame_handler: ?*ChildFrameCreatedHandler = null,
frame_message_handler: ?*FrameMessageHandler = null,

/// Our references on the page's live iframes. Held because a frame's event
/// registrations belong to the frame object, and a frame nobody references is
/// free to go — taking its `WebMessageReceived` subscription with it. Pruned of
/// destroyed frames each time a new one arrives, so a page that replaces its
/// iframes does not grow this for the life of the pane.
frames: std.ArrayListUnmanaged(*frame_iface.ICoreWebView2Frame) = .empty,

/// The `window.open()` this pane exists to BE, from the moment the popup
/// trampoline builds the window until the pane's controller arrives and is
/// handed to the runtime (T163). Null for every ordinary pane.
///
/// While it is set the pane must NOT navigate itself: WebView2 drives the
/// navigation on the web view it is given, and a `Navigate` of our own would
/// race it and break the opener↔popup relationship. `adoptController` is where
/// the two branches part.
popup: ?*PopupRequest = null,

/// How an adopted popup becomes its own ghoztty window (T163). INSTALLED by
/// `Window.createViewerPane`, and the indirection is the same load-bearing one
/// `open_link_split` documents: `App.createWindow` pulls the whole surface and
/// renderer world into comptime analysis, and this file has unit tests that
/// must compile without it. Null for a bare test pane, which has no app to open
/// a window in — the popup then simply does not open, and `Handled` has already
/// seen to it that nothing else does either.
///
/// Keyed on the PANE rather than on its leaf, unlike `open_link_split`: a popup
/// opens a whole new window, so there is no leaf to open it beside, and a
/// pane_view is exactly what a bare test pane must not have (setting one makes
/// `notifyTitle` dereference an undefined `parent_window`).
open_popup_window: ?*const fn (v: *ViewerPane, open: PopupOpen) void = null,

/// How a page's `window.close()` closes this pane (T163) — Mac's
/// `webViewDidClose`. Same indirection and the same pane-keyed signature as
/// `open_popup_window`, for the same two reasons.
close_from_page: ?*const fn (v: *ViewerPane) void = null,

/// The scale this pane's workspace is laid out at while that workspace is
/// PARKED (single-window mode, T3191), or null while it has a window (T3218).
/// A parked workspace's panes sit under the app's park host, a 1x1 popup on the
/// primary monitor, so the host HWND's own DPI names the wrong monitor there -
/// the same trap T3203 closed for terminals. Asked on every scale read rather
/// than cached, so a workspace that is shown or parked later is answered
/// correctly without anyone having to tell the pane. A pane-keyed seam, like
/// `close_from_page`, because a bare test pane leaves `parent_window`
/// undefined; null (every test pane) reads the host's own DPI.
parked_scale: ?*const fn (v: *ViewerPane) ?f32 = null,

// --- Hero-mode thumbnail (T397) -------------------------------------------
// A viewer is a full citizen of the hero carousel, so it owes the carousel a
// tile picture the same way a terminal does. The mechanism is the only part
// that differs: a terminal's renderer thread reads its own GL back buffer
// every 150ms, where a viewer has to ask `CapturePreview` for an encoded PNG
// of the whole page and decode it. See `heroSnapRequest` for what that costs
// and why the cadence is not the terminal's.

/// The last decoded thumbnail, sized to the tile. Owned; `DeleteObject`ed by
/// `deinit` and by each replacement.
snap_dib: ?w32.HANDLE = null,
/// `snap_dib`'s own pixels, bottom-up, valid for as long as it is: the frame a
/// fold carries (T2460) is read from here, as a terminal's is from its DIB.
snap_dib_bits: ?[*]const u8 = null,
snap_dib_w: i32 = 0,
snap_dib_h: i32 = 0,

/// A pane opening out of its strip (T2635) carries the page as it lays out
/// at its NEW size: the page size (`page_rect`) the capture must come back
/// at, set by `exactSnapRequest`. A capture of any other size - one started
/// before the resize, or one the page answered before it re-laid-out - is
/// dropped and asked again, up to `exact_max_tries` times.
exact_want: ?struct { w: i32, h: i32 } = null,
/// The frame `exact_want` asked for is the one in `snap_dib` (T2635).
exact_landed: bool = false,
exact_tries: u8 = 0,
/// The pane is hidden while its page renders (T2635): the controller is
/// visible and awake, its host window is not, so a capture of the page at
/// the opening card's size can answer while nothing of the live page shows.
render_hidden: bool = false,
/// How many times the host window has taken a new size (`WM_SIZE`; T2635):
/// an opening viewer, like a terminal (T2458), is resized once, hidden,
/// before the motion starts, and never again until it lands.
resizes: u32 = 0,

/// When the outstanding capture started, or null when none is: the runtime
/// owes us a completion, and starting a second would race two decodes onto
/// the same fields. Mac's `HeroCarouselView` guards its `takeSnapshot` the
/// same way. A timestamp rather than a flag since T1423, because
/// `CapturePreview` answers only when the page paints — a wedged page used to
/// latch the flag and freeze the tile for the life of the pane; now the guard
/// expires after `hero_snap_schedule.stale_capture_timeout_ms`.
snap_in_flight_since_ms: ?i64 = null,

/// `releaseSnapshot` ran while a capture was in flight (T3145): nothing reads
/// that capture's picture any more, so when it lands it is dropped rather
/// than installed in `snap_dib`, where nothing would free it until the next
/// release or the pane closing (5 MB at 1400x900, 33 MB at 4K). Any new ask
/// (`heroSnapRequest`, `glideSnapRequest`, `exactSnapRequest`) clears it,
/// because from then on somebody wants the frame again.
snap_release_pending: bool = false,

/// Generation of the newest capture started (T1423). Each capture's handler
/// carries the generation it was started under, so the late answer to one
/// that went stale and was superseded is recognised and dropped: it must not
/// clear the NEWER capture's guard, nor decode the stream that capture is
/// still writing into.
snap_gen: u32 = 0,

/// The stream the in-flight capture is writing into. Owned by the pane, not
/// by the handler, so a pane that dies mid-capture still releases it.
snap_stream: ?*iface.IStream = null,

/// Tile size the last capture was scaled for, and the moment one was last
/// ASKED for (see `heroSnapRequest` for why the attempt, not the success, is
/// what the refresh floor is measured from).
snap_w: i32 = 0,
snap_h: i32 = 0,
snap_asked_ms: i64 = 0,

/// Hash of the encoded PNG behind `snap_dib`, and of the size it was decoded
/// at (T3050, PA-V18). A capture that answers the same bytes at the same size
/// is the picture the tile already shows, so it is not decoded again.
snap_png_hash: ?u64 = null,
/// The last capture came back identical to the picture held: the tile waits
/// `hero_snap_schedule.settledIntervalMs` before asking again, until the user
/// does something in the window or the page loads or reloads (T3050).
snap_unchanged: bool = false,

/// A newly decoded thumbnail is in `snap_dib` and the tile has not repainted
/// yet — the viewer's half of `Surface.snap_seq != snap_dib_seq`.
snap_dirty: bool = false,

/// Back-pointer to the split-tree leaf that owns this pane, set by
/// `PaneView.createViewer`. It is `Surface.pane_view`'s twin and exists for the
/// same reason: a title change has to name a LEAF to the window, and the pane
/// is what the title arrives at. Null for a pane that is not in a tree — which
/// is every pane in a unit test, and the reason `notifyTitle` is a no-op rather
/// than a dereference there.
pane_view: ?*PaneView = null,

/// How a linked markdown file becomes a viewer split (T392). INSTALLED by
/// `Window.createViewerPane` rather than called into `Window` directly, and
/// the indirection is load-bearing: `newViewerSplitAt` pulls the whole
/// surface/renderer world into comptime analysis, and this file has unit
/// tests — the win32 test binary would then need the OTHER apprt's renderer
/// branch (GTK modules it is never given) just to compile. Null for a bare
/// test pane, which has no tree to split anyway.
open_link_split: ?*const fn (pv: *PaneView, location: []const u8, origin: ?[]const u8) void = null,

/// How an app keybind chord reaches the window (T394, T1803): asked with
/// `perform = false` whether the window takes the chord from the page, then
/// with `perform = true` to carry it out (`Window.viewerChord`). The same
/// load-bearing indirection as `open_link_split`, for the same reason: the
/// dispatch reaches `addTab`/`newSplitAt`/`App.createWindow`, which pull the
/// renderer world into comptime analysis. Null for a bare test pane — the
/// page then keeps every bound chord.
viewer_chord: ?*const fn (pv: *PaneView, event: inputpkg.KeyEvent, perform: bool) bool = null,

/// The app's shared environment, kept for the life of the pane because
/// `CreateWebResourceResponse` lives on it and the resource handler needs one
/// per intercepted request. Our own reference; released in `deinit`.
env: ?*iface.ICoreWebView2Environment = null,

/// The document's headings, as the page last reported them. Owned — both the
/// slice and every string in it. This is Mac's `setTOCItems` input; T160 draws
/// the card from it.
headings: []Heading = &.{},

/// The heading the reader is currently in, or null when the page says there is
/// none. Mac's `activeHeadingID`. Owned.
active_heading: ?[]u8 = null,

/// Physical pixels per DIP for this pane's monitor. Re-read from the host
/// window on every bounds sync.
scale: f32 = 1.0,

/// Inside the window's modal size loop (`WM_ENTERSIZEMOVE` ..
/// `WM_EXITSIZEMOVE`), set by the window as it does the terminals'
/// `in_live_resize`. A move in it owes WebView2 its parent-position refresh,
/// paid once at the end (`settleMove`) rather than on every step (T2577).
in_size_loop: bool = false,
move_owed: bool = false,

/// True only while the window drains this pane's held bounds sync after a
/// live layout batch (a divider drag or a fold glide, T2838). The nav bar
/// reads it to leave its tooltip rects until the motion settles.
live_layout: bool = false,

/// The pane background the host window paints before/instead of content.
/// Copied from the window's config at construction.
bg: color_math.Rgb = .{ .r = 0x28, .g = 0x2C, .b = 0x34 },

/// What the page's `prefers-color-scheme` should say (T90a design §14).
/// `auto` is also the degrade for a runtime too old to have a profile.
/// The OS's report; on glass the page is told the sheet's instead
/// (`pageScheme`).
color_scheme: iface.PreferredColorScheme = .auto,

/// This pane's slice of its window's desk while it sits on a glass sheet
/// (T1885), handed over by the window on every desk paint; null off glass.
/// The host paints the sheet over it, and our own pages go see-through so
/// the sheet is their background, as it is a terminal's.
glass: ?pane_elevation.GlassBackdrop = null,

/// The window's desk, which the sheet reads `glass` out of at paint time
/// (T1923) - the bitmap the window paints this pane's card rim on, so the
/// two meet exactly, and a read per pixel where evaluating the gradient was
/// the whole of a divider drag's viewer paint. Set by the window with
/// `glass`; null in a test, or before the window has painted a desk, and then
/// the gradient is evaluated as before.
glass_desk: ?*const PaneDesk = null,

/// The glass sheet's pixels, kept between paints and grown only when a paint
/// needs more (T3041) - before it, every `WM_PAINT` on glass made and freed a
/// whole-client DIB (5 MB at 1400x900, 33 MB at 4K) on every resize step.
/// Given back when the pane leaves glass, when it is hidden (T3310), in
/// `releaseSnapshot`, and in `deinit`; shrunk when the pane gets much smaller
/// (`glassBufLen`).
glass_buf: []u32 = &.{},

/// The web view's rect in host coordinates, as `syncBounds` last placed it
/// (T3041): under a ready, opaque page the sheet there is never seen, so the
/// glass paint skips it. Null until the controller has been placed.
page_rect: ?w32.RECT = null,

/// The bounds `preSizePage` last asked the web view for, ahead of the host
/// (T4019); null once `syncBounds` has placed it exactly again. While set, the
/// page is larger than its host and the host clips it, so `dropPageAhead`
/// puts it back when the drag stops.
ahead_rect: ?w32.RECT = null,

/// The host's client size as `syncBounds` last saw it (T2654), so a resize
/// can paint what it uncovered before the frame is composed.
synced_w: i32 = 0,
synced_h: i32 = 0,

/// The next glass paint lays the whole client, whatever was invalidated
/// (T3041). Set when the sheet itself changes - a new slice of the desk, a
/// resize, the page turning opaque or see-through - so the part under the
/// web view, which only an update region can name, is never left holding an
/// old sheet. Every other paint lays only its dirty rect.
glass_full_due: bool = true,
/// Whether the last glass paint skipped the sheet under an opaque page.
glass_skipped_page: bool = false,

/// Live reload (T391): watches `file_path`'s directory and posts
/// `WM_APP_VIEWER_RELOAD` at this pane's host window when the document
/// changes. Idle in web mode, and idle for a pane that has no host window yet
/// — which is the whole of the unit-test population that never opens one.
watcher: viewer_watcher.Watcher = .{},

/// The navigation chrome (T159). Null when its window could not be created —
/// the pane then has no bar, which is a degradation, not a broken pane.
nav: ?*ViewerNavBar = null,

/// Everything a `git-status:` / `git-diff:<revspec>` pane asks git for, and the
/// worker that asks off the UI thread (T463). Null until the pane has an
/// allocator and a host window to hand it — which is every pane before `start`,
/// and every unit test that drives a bare pane: a pane like that runs no git.
diff_probe: ?ViewerDiffProbe = null,

/// The working-tree poll's pause while the pane is hidden (T2913, Mac
/// 68a8344f0): a tick that lands on a minimized or covered window, or a tab
/// nobody is looking at, runs no git and is remembered; `setVisible(true)`
/// pays it with one listing straight away.
diff_poll_gate: hidden_poll.Gate = .{},

/// The file watcher's re-render gate (T3037, PA-V05): a save that lands while
/// the pane is hidden renders nothing and is paid once by `setVisible(true)`,
/// and a save that left the file's size and time where the last render saw
/// them renders nothing at all.
file_reload_gate: reload_gate.Gate = .{},

/// The hidden page's sleep (T3035, PA-V03): trimmed the moment the pane
/// hides, suspended once it has stayed hidden for
/// `viewer_suspend.suspend_delay_ms`, woken before any renderer-bound work.
sleep_gate: viewer_suspend.Gate = .{},

/// Which file of the current diff the page is showing, as an index into the
/// probe's list. Null before the first patch has been asked for.
///
/// Kept as a PATH as well, because a refresh rebuilds the list and the index
/// alone would then name whatever moved into that slot — a file that was
/// staged out from under the reader.
diff_file: ?[]u8 = null,

/// The side panel's file tree for the current diff: the changed files nested
/// by directory, rebuilt whenever the listing moves (T464). Null whenever the
/// pane is not showing a diff, which is also what tells the shared side-panel
/// card to list FILES instead of a document's headings.
diff_tree: ?file_tree.Tree = null,

/// Folder keys (`<origin>:<path>`) the reader has clicked shut in that tree.
/// Owned. Kept on the PANE rather than in the tree because it has to survive
/// every rebuild — a working-tree poll re-runs every two seconds, and a
/// folder that re-opened itself twice a minute would be unusable.
diff_collapsed: std.ArrayList([]u8) = .empty,

/// What the reader has typed into the card's filter field (T1336), UTF-8,
/// owned. On the PANE for the reason `diff_collapsed` is: a working-tree poll
/// rebuilds the tree every two seconds, and a filter that forgot itself on
/// every rebuild would be no filter at all.
diff_filter: std.ArrayList(u8) = .empty,

/// Whether the page has been given a listing since it last loaded. A poll only
/// redraws when the file list MOVED, so without this a freshly-loaded page
/// whose diff has not changed would be handed nothing and stay blank — Mac's
/// `force` flag, for the same case.
diff_pushed: bool = false,

/// The layout the diff page renders in. Seeded from the persisted preference
/// the first time a diff opens and written back whenever the bar's toggle
/// flips it (T817), so the choice follows the reader across panes and sessions
/// the way Mac's `diffViewStyle` default does.
///
/// `null` until that first read: the preference needs an allocator, and a pane
/// that never shows a diff must not pay for a file open.
diff_style: ?viewer_diff.Style = null,

/// The find-in-page card (T1184). Built on the first ctrl+F (`ensureFindBar`,
/// T3054), not with the pane: most viewers are never searched, and the card
/// is two windows (card + EDIT) plus fonts and a brush that every pane paid
/// for up front before this.
find_bar: ?*ViewerFindBar = null,

/// The allocator `ensureNav` was handed, kept so chrome built LATER - today the
/// find card on its first open - can be built from a key handler that has no
/// allocator of its own. Null until the nav bar's two halves exist, which is
/// also the earliest a find card could be parented.
chrome_alloc: ?Allocator = null,

/// Whether the card is up. Ephemeral like `toc_open`: a restored pane
/// comes back with no card, because the highlights it would be counting died
/// with the page state.
find_open: bool = false,

/// What the user has typed. On the PANE, not on the card, and it OUTLIVES the
/// card being closed — that is what makes ctrl+G resume the last search the
/// way every browser does, and what makes ctrl+F come back to it selected.
find_query: [viewer_find.max_query]u8 = undefined,
find_query_len: usize = 0,

/// The colour a website or loose `.html` page paints its canvas with, as the
/// injected blob last reported it (T1990); null until it reports, or when the
/// page sets none and the browser's white shows. The card around the page
/// takes this colour, so a dark page is not ringed in white.
page_bg: ?color_math.Rgb = null,

/// The table-of-contents card (T160). Created lazily the first time a
/// document reports 2+ headings; null before that, and null when its window
/// could not be created (a degradation, not a broken pane).
toc: ?*ViewerTOCPanel = null,

/// Which presentation the card is in right now. `compact` pins the nav bar
/// open (its contents button is the card's only opener).
toc_mode: toc_layout.Mode = .hidden,

/// Whether the compact overlay is toggled open. Deliberately EPHEMERAL — it
/// must not survive a session restore, because restoring an overlay would
/// hide the content it covers (docs/claude/viewers.md's viewer contract).
toc_open: bool = false,

/// The shared card-width preference, DIP. 0 = not loaded yet; read from
/// `viewer_prefs` the first time a card is needed.
toc_width_dip: f32 = 0,

/// The gutter width last pushed to the page (CSS px), so bounds syncs do not
/// spam `setGutter`. -1 forces the next push — set whenever a render has
/// reset the page's own padding.
toc_gutter_css: f32 = 0,

/// The last FILE location this pane rendered, kept across web navigations —
/// it is what Back re-renders when the browser walks history onto the
/// bundled template again (Mac's `fileLocation`, which its `syncMode` reads
/// for exactly this). Owned. Distinct from `file_path`: that one is nulled
/// the moment the pane goes web so the watcher disarms.
file_location: ?[:0]u8 = null,

/// The directory a rendered `.html` page is allowed to read from (T601): the
/// viewed file's OWN directory, recursively, and nothing above it. Owned; null
/// in every other mode.
///
/// PINNED when the pane enters html mode, not re-derived per navigation. A
/// local site whose index links into `docs/` navigates the pane to
/// `docs/page.html`, and re-deriving the root from the new file would move the
/// grant down with it — the page's own `../style.css` would then be an escape
/// out of a root it defined, and a link back up would 404. Mac's grant has the
/// same shape for the same reason: it is passed once, to `loadFileURL`.
html_root: ?[]u8 = null,

/// The page-host URL `html_root`'s current file is served at, derived once per
/// navigation. Owned; null in every other mode.
///
/// Stored rather than rebuilt because `applyNavigation` has no allocator — it
/// runs from the reload path and from controller adoption as well as from
/// `navigate`, and a navigation target it could fail to build is a pane that
/// silently shows nothing.
html_url: ?[:0]u8 = null,

/// Whether the html pane is showing the TEMPLATE's error card instead of its
/// page, because the file could not be read when the navigation was issued
/// (T601). Cleared by every navigation that finds the file again.
///
/// A missing file is the one case where an html pane loads the template: our
/// resource handler would answer 404 and Chromium would paint its own
/// can't-be-reached page, which says nothing about which file or why. Mac gets
/// its card from `renderFileContent` for the same reason.
html_fallback: bool = false,

/// History availability as of the last `HistoryChanged`. Mirrored onto the
/// bar; read directly by the live test.
can_go_back: bool = false,
can_go_forward: bool = false,

/// Our references on the T159 event handlers, same rule as the others.
source_handler: ?*SourceChangedHandler = null,
history_handler: ?*HistoryChangedHandler = null,

/// The module instance the host window was created with, kept so the nav bar
/// can be created from whichever of the two setup calls runs second.
hinstance: ?w32.HINSTANCE = null,

/// Unfocused-split dim overlay (T380): the same T74 layered popup a terminal
/// pane shows, owned by the host window. Created lazily on first show, so a
/// pane that is never part of a split never pays for one.
dim_overlay: ?*DimOverlay = null,

// -------------------------------------------------------------------------
// Construction
// -------------------------------------------------------------------------

/// Allocate and initialize a viewer pane. The caller owns the returned
/// pointer until it is handed to a `PaneView`.
pub fn create(alloc: Allocator, parent: *Window) Allocator.Error!*ViewerPane {
    const self = try alloc.create(ViewerPane);
    self.* = .{ .parent_window = parent };
    var bytes: [16]u8 = undefined;
    std.crypto.random.bytes(&bytes);
    _ = pane_id_mod.format(&self.pane_id, bytes);

    // Snapshot what the paint and WebView2 paths need, so neither has to reach
    // back through `parent_window` (see that field's comment).
    self.scale = parent.scale;
    const c = parent.app.config.background;
    self.bg = .{ .r = c.r, .g = c.g, .b = c.b };
    // Seed the scheme from the OS now rather than waiting for the next
    // `reportColorScheme`: a pane created between two OS theme changes would
    // otherwise sit on AUTO, which is nearly right and not the same thing.
    self.color_scheme = if (Window.systemColorScheme() == .dark) .dark else .light;
    return self;
}

/// Adopt a restored pane id in place of the one `create` generated (T591).
///
/// Call BEFORE the pane is published anywhere — before its host window exists,
/// before it navigates, before `+list --json` can see it — so nothing ever
/// observes the generated id for a pane that is restoring. A malformed value is
/// dropped rather than producing a pane that answers to garbage, exactly as
/// `Surface.init` treats its own override.
pub fn adoptPaneId(self: *ViewerPane, id: ?[]const u8) void {
    const pid = id orelse return;
    if (!pane_id_mod.isValid(pid)) {
        log.warn("session-restore: ignoring malformed viewer pane id '{s}'", .{pid});
        return;
    }
    @memcpy(&self.pane_id, pid[0..pane_id_mod.len]);
}

pub fn deinit(self: *ViewerPane, alloc: Allocator) void {
    // Before anything else: the watcher owns a THREAD that posts at this pane's
    // host window, and `stop` joins it. Every teardown below — the host window,
    // `file_path` — is something that thread's message would arrive at.
    self.watcher.stop();
    self.releaseGlassBuf();
    // The hero thumbnail's stream and DIB, before the token below goes dead:
    // an in-flight capture's completion handler reads them THROUGH the token,
    // so clearing them first is what makes the null-pane check sufficient.
    self.deinitHeroSnap();
    self.releaseWebView(alloc);
    // A pane that dies before its controller arrives still owes the opening
    // script an answer (T163). Releasing the last reference here is what turns
    // its `window.open()` into a null return instead of a permanent wait.
    if (self.popup) |req| {
        req.release();
        self.popup = null;
    }
    if (self.env) |e| {
        e.release();
        self.env = null;
    }
    self.deinitRest(alloc);
}
/// Retire one controller and its callback token before another can start.
fn releaseWebView(self: *ViewerPane, alloc: Allocator) void {
    // In-flight callbacks keep their token alive but can no longer reach this pane.
    if (self.pending) |p| {
        p.pane = null;
        p.release();
        self.pending = null;
    }
    // A page held in a leaving layer lets go first (T4624).
    viewer_fade_park.release(self);
    if (self.hwnd) |h| {
        _ = w32.KillTimer(h, suspend_timer_id);
        _ = w32.KillTimer(h, hang_timer_id);
    }
    self.sleep_gate = .{};
    self.hang_watch = .{};
    self.self_nav_pending = 0;
    if (self.controller) |c| {
        // `Close` is what tears down the browser-side view; releasing without
        // it leaks a renderer process for the life of the app.
        c.close();
        c.release();
        self.controller = null;
    }
    self.dropCompPage();
    if (self.new_window_handler) |h| {
        h.release();
        self.new_window_handler = null;
    }
    if (self.web_message_handler) |h| {
        h.release();
        self.web_message_handler = null;
    }
    if (self.resource_handler) |h| {
        h.release();
        self.resource_handler = null;
    }
    if (self.navigation_handler) |h| {
        h.release();
        self.navigation_handler = null;
    }
    if (self.navigation_starting_handler) |h| {
        h.release();
        self.navigation_starting_handler = null;
    }
    if (self.title_handler) |h| {
        h.release();
        self.title_handler = null;
    }
    if (self.favicon_handler) |h| {
        h.release();
        self.favicon_handler = null;
    }
    if (self.process_failed_handler) |h| {
        h.release();
        self.process_failed_handler = null;
    }
    if (self.accel_handler) |h| {
        h.release();
        self.accel_handler = null;
    }
    if (self.got_focus_handler) |h| {
        h.release();
        self.got_focus_handler = null;
    }
    if (self.window_close_handler) |h| {
        h.release();
        self.window_close_handler = null;
    }
    self.releaseFrames(alloc);
    if (self.source_handler) |h| {
        h.release();
        self.source_handler = null;
    }
    if (self.history_handler) |h| {
        h.release();
        self.history_handler = null;
    }
}
/// The rest of `deinit`: the pane's own chrome and state, after its web view.
fn deinitRest(self: *ViewerPane, alloc: Allocator) void {
    self.clearHeadings(alloc);
    // The TOC panel after clearHeadings (whose hook just emptied its
    // borrowed rows) and before the host window, for the nav bar's reason.
    if (self.toc) |panel| {
        panel.destroy();
        self.toc = null;
    }
    // The bar before the host window: it is the host's child, and destroying
    // it while its back-pointers are intact is the ordered half of the pair
    // (DestroyWindow(host) would take it down as an anonymous child).
    if (self.nav) |nav| {
        nav.destroy();
        self.nav = null;
    }
    // The find card is its sibling and goes on the same terms. Its QUERY is
    // a plain array on the pane, so nothing outlives this.
    if (self.find_bar) |bar| {
        bar.destroy();
        self.find_bar = null;
    }
    self.find_open = false;
    self.find_query_len = 0;
    // A right-click whose menu never got its message hop (T826): the pane is
    // going, so the target goes with it.
    if (self.link_menu_target) |t| alloc.free(t);
    self.link_menu_target = null;
    // After the bar and before the host window (T463): `deinit` JOINS whatever
    // git worker is out, and its completion post dies with the window it was
    // addressed to.
    if (self.diff_probe) |*probe| {
        probe.deinit();
        self.diff_probe = null;
    }
    // The three file workers below never hold the close (T3311): a decode or
    // read still out is answered with nothing here and left to its worker,
    // which frees it when the disk answers - a slow share no longer freezes
    // the window on the way out.
    //
    // T3043: answers any parked picture request with nothing, since the page
    // asking is going away.
    if (self.image_decode) |*decoder| {
        decoder.deinit();
        self.image_decode = null;
    }
    // T3224: an in-flight document read's script dies with the page it was
    // for.
    if (self.document_read) |*reader| {
        reader.deinit();
        self.document_read = null;
    }
    // T3245: answers every parked resource request with nothing, since the
    // page asking is going away.
    if (self.resource_serve) |*serve| {
        serve.deinit();
        self.resource_serve = null;
    }
    // A test build waits for any read it just let go of, so a test's
    // leak-checked allocator never ends with a job still out on a worker.
    if (comptime builtin.is_test) _ = worker_handoff.waitIdle(10_000);
    // The staged pictures go with the pane (T3241). A stage copy still out
    // (T3311) removes its own file, and the folder when that empties it; a
    // folder left behind is swept as abandoned once its owner lock closes.
    if (self.image_scratch) |*c| {
        c.release(alloc);
        self.image_scratch = null;
    }
    if (self.image_staged) |f| alloc.free(f);
    self.image_staged = null;
    if (self.diff_file) |f| alloc.free(f);
    self.diff_file = null;
    self.clearDiffTree(alloc);
    self.diff_collapsed.deinit(alloc);
    self.diff_filter.deinit(alloc);
    // Destroy the dim overlay before the host window (its owner) is gone —
    // the same ordering Surface.deinit keeps for its own (T380).
    if (self.dim_overlay) |d| {
        d.destroy();
        self.dim_overlay = null;
    }
    if (self.hwnd) |h| {
        _ = w32.SetWindowLongPtrW(h, w32.GWLP_USERDATA, 0);
        _ = w32.DestroyWindow(h);
        self.hwnd = null;
    }
    if (self.title) |t| alloc.free(t);
    self.clearFavicon();
    if (self.rehost_url) |u| alloc.free(u);
    self.rehost_url = null;
    self.rehost_scroll = null;
    if (self.location) |l| alloc.free(l);
    if (self.home_location) |l| alloc.free(l);
    if (self.origin_directory) |d| alloc.free(d);
    if (self.file_path) |p| alloc.free(p);
    if (self.file_location) |l| alloc.free(l);
    if (self.resources_dir) |d| alloc.free(d);
    if (self.html_root) |d| alloc.free(d);
    if (self.html_url) |u| alloc.free(u);
    self.title = null;
    self.location = null;
    self.home_location = null;
    self.origin_directory = null;
    self.file_path = null;
    self.file_location = null;
    self.resources_dir = null;
    self.html_root = null;
    self.html_url = null;
    self.html_fallback = false;
    self.state = .idle;
}

/// This pane's stable id (T113).
pub fn paneId(self: *const ViewerPane) []const u8 {
    return &self.pane_id;
}

/// Replace the pane title and push it up the T92 chain — pane → tab label →
/// titlebar — which is the same chain `Surface.setTitle` drives for a terminal.
/// Dupes; the pane owns the copy.
///
/// An unchanged title returns early rather than re-notifying: a website fires
/// `DocumentTitleChanged` more than once for one page, and each notification
/// walks the tab strip and repaints it.
pub fn setTitle(self: *ViewerPane, alloc: Allocator, value: []const u8) Allocator.Error!void {
    if (self.title) |t| if (std.mem.eql(u8, t, value)) return;
    const dup = try alloc.dupeZ(u8, value);
    if (self.title) |t| alloc.free(t);
    self.title = dup;
    self.notifyTitle();
}

/// Tell the owning window this pane's title changed. A no-op for a pane that is
/// not in a split tree yet (every pane under unit test, and a pane between
/// `create` and the tree taking it).
fn notifyTitle(self: *ViewerPane) void {
    const pv = self.pane_view orelse return;
    const t = self.title orelse return;
    self.parent_window.onPaneTitleChanged(pv, t);
}

// -------------------------------------------------------------------------
// Host window
// -------------------------------------------------------------------------

/// Register the viewer host window class. Called once from `App.init`;
/// returns the atom, or 0 on failure (which `App` treats as fatal, like the
/// other two classes).
pub fn registerClass(hinstance: ?w32.HINSTANCE) u16 {
    const wc = w32.WNDCLASSEXW{
        .cbSize = @sizeOf(w32.WNDCLASSEXW),
        // The card is centered, so every resize has to repaint the whole
        // client area, not just the newly exposed strip.
        .style = w32.CS_HREDRAW | w32.CS_VREDRAW,
        .lpfnWndProc = &wndProc,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = hinstance,
        .hIcon = null,
        .hCursor = w32.LoadCursorW(null, w32.IDC_ARROW),
        // No class background brush: every pixel is painted in WM_PAINT from
        // the pane's own background color, which is the terminal's, not a
        // system color.
        .hbrBackground = null,
        .lpszMenuName = null,
        .lpszClassName = CLASS_NAME,
        .hIconSm = null,
    };
    return w32.RegisterClassExW(&wc);
}

/// Create the host window as a child of `parent_hwnd` at `rect`.
///
/// Takes primitives rather than reading `parent_window` so the whole host
/// floor is drivable from a test against a bare parent window.
pub fn createHostWindow(
    self: *ViewerPane,
    hinstance: ?w32.HINSTANCE,
    parent_hwnd: w32.HWND,
    rect: w32.RECT,
) !void {
    std.debug.assert(self.hwnd == null);
    const hwnd = w32.CreateWindowExW(
        0,
        CLASS_NAME,
        std.unicode.utf8ToUtf16LeStringLiteral(""),
        // WS_CLIPCHILDREN: WebView2 parents its own Chromium windows inside
        // this one, and painting the background over them is a flicker the
        // user reads as a flash on every resize.
        //
        // WS_VISIBLE because the pane is born `visible = true` and
        // `setVisible` is a no-op for a value it already holds — a host window
        // created hidden would depend on a layout pass to appear, which is a
        // second source of truth for the same bit. `Surface.init` shows its
        // child window for the same reason.
        // WS_CLIPSIBLINGS: a viewer pane sits in the same split tree as the
        // terminal panes, so it takes the same no-overpaint contract (T1031).
        w32.WS_CHILD | w32.WS_CLIPCHILDREN | w32.WS_CLIPSIBLINGS | w32.WS_VISIBLE_STYLE,
        rect.left,
        rect.top,
        @max(rect.right - rect.left, 1),
        @max(rect.bottom - rect.top, 1),
        parent_hwnd,
        null,
        hinstance,
        null,
    ) orelse return error.Win32Error;
    self.hwnd = hwnd;
    self.hinstance = hinstance;
    _ = w32.SetWindowLongPtrW(hwnd, w32.GWLP_USERDATA, @bitCast(@intFromPtr(self)));
    self.readScale();

    if (self.pending) |p| self.ensureNav(p.alloc, hinstance, hwnd);
}

/// Make the host - and every GDI-painted window inside it (nav bar, find bar,
/// TOC, the placeholder and error cards) - compose fully opaque
/// inside a per-pixel-alpha top-level (T1787).
///
/// That top-level is composed by the alpha channel of its pixels, and GDI
/// writes alpha 0, so without this the viewer's chrome paints invisible - the
/// desktop shows through the nav bar with only its glyphs left. A LAYERED
/// child gets its own surface, composed opaque (`Window.composeOpaqueLayer`).
/// One style bit here covers every present and future GDI child of the host,
/// which rewriting each painter could not promise.
pub fn composeOpaque(self: *ViewerPane) void {
    const hwnd = self.hwnd orelse return;
    Window.composeOpaqueLayer(hwnd, "viewer host");
}

/// Create the nav bar once both halves exist: the host window to parent it
/// and an allocator to own it. Called from whichever of `createHostWindow` /
/// `start` runs second — the two orders are both live (PaneView starts the
/// async chain after the window; the unit tests too, but nothing enforces it).
fn ensureNav(self: *ViewerPane, alloc: Allocator, hinstance: ?w32.HINSTANCE, hwnd: w32.HWND) void {
    if (self.nav != null) return;
    self.nav = ViewerNavBar.create(alloc, self, hinstance, hwnd);
    if (self.nav == null) log.warn("viewer nav bar could not be created; pane has no chrome", .{});
    self.pushAddress();
    // A pane is normally told where to go long before its bar exists, so the
    // home it recorded then is replayed here -- the same rule `pushAddress`
    // above already follows.
    self.pushHome();
    // ...and so is the pane's mode, for the same reason and with the same
    // rule: a diff pane is told what it is showing long before it has a bar
    // to put the change controls on (T817).
    self.pushDiffControls();
    // The diff loader (T463) needs the same two halves. Its first listing is asked for by
    // the page-ready call rather than here, because a listing pushed before the
    // template exists has nowhere to land.
    if (self.diff_probe == null) {
        self.diff_probe = ViewerDiffProbe.init(alloc);
        self.diff_probe.?.attach(hwnd, WM_APP_VIEWER_DIFF);
        self.syncDiffPoll();
    }
    // ...and so does the image decoder (T3043), which answers a parked
    // picture request from its completion at this same window.
    if (self.image_decode == null) {
        self.image_decode = ViewerImageDecode.init(alloc);
        self.image_decode.?.attach(hwnd, WM_APP_VIEWER_IMAGE);
    }
    // ...and so does the document reader (T3224), whose completion carries a
    // markdown or code file's finished script to the page.
    if (self.document_read == null) {
        self.document_read = ViewerDocumentRead.init(alloc);
        self.document_read.?.attach(hwnd, WM_APP_VIEWER_DOCUMENT);
    }
    // ...and so does the resource worker (T3245), whose completion answers
    // the page's parked requests for its pictures, stylesheets and scripts.
    if (self.resource_serve == null) {
        self.resource_serve = ViewerResourceServe.init(alloc);
        self.resource_serve.?.attach(hwnd, WM_APP_VIEWER_RESOURCE);
    }
    // The find card (T1184) needs the same two halves, but is NOT built here
    // (T3054): `openFind` builds it on the first ctrl+F from the allocator
    // kept below. Its EDIT's keys are routed from the main message loop by
    // `ViewerFindBar.owningEdit`, which asks the window that holds the caret,
    // so a card that did not exist before ctrl+F is routed exactly like one
    // that did: `openFind` creates it and focuses its field in the same call.
    self.chrome_alloc = alloc;
    // Last, once there IS a bar: place it and inset the content below it, so
    // the page paints once at its final size rather than being pushed down by
    // chrome that arrived later (T1185).
    self.syncBounds();
}

/// Mirror of `Surface.setVisible`. A viewer has no renderer thread to park, so
/// this hides the host window and tells the controller to stop rendering —
/// the WebView2 half matters: an invisible-but-live view keeps compositing.
pub fn setVisible(self: *ViewerPane, visible: bool) void {
    // A page rendering for an opening card (T2635) has a visible controller
    // under a hidden host: hiding it must reach the controller all the same.
    const was_rendering = self.render_hidden;
    self.render_hidden = false;
    if (self.visible == visible and !(was_rendering and !visible)) return;
    self.visible = visible;
    // A hidden pane paints no sheet, so its pane-sized pixels go (T3310);
    // the first paint after the show grows them back.
    if (!visible) self.releaseGlassBuf();
    // A page held in a leaving layer pauses when it lets go (T4624).
    const held = self.comp_fading and !visible;
    if (self.controller) |c| if (!held) {
        _ = c.setVisible(visible);
    };
    if (self.hwnd) |h| {
        _ = w32.ShowWindow(h, if (visible) w32.SW_SHOW else w32.SW_HIDE);
    }
    // A composition-hosted page shows by its visual's clip (T4077).
    self.placeCompPage();
    // The controller's `IsVisible` is what pauses the PAGE (T2913): a hidden
    // WebView2 produces no frames, so an animated image holds its frame and
    // goes on from there when shown - Mac's `ViewerImageView.advanceFrame`.
    log.debug("viewer pane {s}: page {s}", .{ self.paneId(), if (visible) "shown" else "paused (hidden)" });
    // A warm page stays warm through the whole adoption that brings it back
    // (T4636): the occlusion refresh shows the tab and `showTabIndex` then
    // hides and re-shows it, so the flag is cleared only once the adoption
    // is over (`window_pane_handoff.endWarmPark`), never by the first show.
    if (!held and !(self.warm_park and !visible)) self.applySleep(visible);
    // A pane born into a background tab starts its web view the first time it
    // is shown (T3036); the controller then adopts this visibility.
    const started = visible and self.payDeferredStart();
    // A renderer that died while hidden is replaced now (T3146). Its reload
    // re-renders the file as it stands, so it is also the catch-up for a save
    // that landed meanwhile.
    const reloaded = visible and self.process_reload_gate.shown() and self.reloadDeadPage();
    if (reloaded) log.info("viewer pane {s}: dead renderer reloaded on show (T3146)", .{self.paneId()});
    // The `git-status:` poll stops outright while hidden (T3049) - a tick
    // that only decided to skip still woke the app every two seconds - and
    // starts again on show. A poll the hide cost is paid now, once, so a
    // change made meanwhile is on screen as the pane is - not one interval
    // later.
    self.syncDiffPollVisibility(visible);
    // Likewise a save of the viewed file that landed while hidden (T3037) -
    // unless the web view only started just now, whose first load reads the
    // file as it stands and is the catch-up.
    if (visible and self.file_reload_gate.reveal()) {
        if (started or reloaded) {
            self.file_reload_gate.note(self.fileStamp());
        } else {
            log.debug("viewer pane {s}: file reload catch-up on show", .{self.paneId()});
            self.fileSaved();
        }
    }
}

/// The viewed file's size and modification time, or null when there is no
/// file or it cannot be read - which the gate answers with a render, so the
/// page's own error card is what reports it.
fn fileStamp(self: *const ViewerPane) ?reload_gate.Stamp {
    const path = self.file_path orelse return null;
    const st = std.fs.cwd().statFile(path) catch return null;
    return .{ .size = st.size, .mtime = st.mtime };
}

/// The watcher's debounced save landed (T391), through the T3037 gate: hidden
/// panes owe it, an unchanged file skips it, and everything else re-renders.
fn fileSaved(self: *ViewerPane) void {
    // A hidden pane does not even stat: a writer saving ten times a second
    // must cost a hidden pane nothing but this branch.
    const now = if (self.visible) self.fileStamp() else null;
    switch (self.file_reload_gate.save(self.visible, now)) {
        .owed => log.debug("viewer pane {s}: file reload owed (hidden)", .{self.paneId()}),
        .unchanged => log.debug("viewer pane {s}: file reload skipped (unchanged)", .{self.paneId()}),
        .render => {
            log.debug("viewer pane {s}: file reload rendering", .{self.paneId()});
            self.reloadContent(.file_changed);
        },
    }
}

/// Trim, and later suspend, a hidden page; undo both when shown (T3035,
/// PA-V03). `IsVisible = false` alone stops frames but leaves the renderer's
/// heap and the page's timers running. Each half is optional on the runtime:
/// one that predates `ICoreWebView2_19` or `_3` skips that half and keeps the
/// T2913 pause, which is all it had before.
pub fn applySleep(self: *ViewerPane, visible: bool) void {
    const c = self.controller orelse return;
    const web = c.coreWebView() orelse return;
    defer web.release();
    if (visible) {
        const a = self.sleep_gate.show();
        if (a.cancel_timer) {
            if (self.hwnd) |h| _ = w32.KillTimer(h, suspend_timer_id);
        }
        if (a.@"resume") resumeWeb(web);
        if (a.restore_level) {
            handoff_profile.count(.wakes);
            setMemoryLevel(web, .normal);
            log.debug("viewer pane {s}: renderer woken (shown)", .{self.paneId()});
        }
    } else {
        const a = self.sleep_gate.hide();
        if (a.trim) {
            handoff_profile.count(.trims);
            setMemoryLevel(web, .low);
            log.debug("viewer pane {s}: renderer memory target low (hidden)", .{self.paneId()});
        }
        if (a.arm_timer) self.armSuspendTimer();
    }
}

fn armSuspendTimer(self: *ViewerPane) void {
    const h = self.hwnd orelse return;
    // An id that already has a timer restarts it: work on a hidden page pushes
    // its sleep back rather than stacking a second one.
    _ = w32.SetTimer(h, suspend_timer_id, viewer_suspend.suspend_delay_ms, null);
}

fn setMemoryLevel(web: *iface.ICoreWebView2, level: iface.MemoryUsageTargetLevel) void {
    const v19 = web.queryV19() orelse return;
    defer v19.release();
    if (!v19.setMemoryUsageTargetLevel(level)) log.debug("MemoryUsageTargetLevel={s} refused", .{@tagName(level)});
}

fn resumeWeb(web: *iface.ICoreWebView2) void {
    const v3 = web.queryV3() orelse return;
    defer v3.release();
    if (!v3.@"resume"()) log.debug("viewer Resume refused", .{});
}

/// The suspend timer fired: ask the runtime to suspend the page, if the pane
/// is still hidden and nothing woke it meanwhile.
fn suspendIfStillHidden(self: *ViewerPane) void {
    if (!self.sleep_gate.timerFired(self.visible)) return;
    if (!self.startTrySuspend()) self.sleep_gate.suspendCompleted(false);
}

fn startTrySuspend(self: *ViewerPane) bool {
    const c = self.controller orelse return false;
    const p = self.pending orelse return false;
    const web = c.coreWebView() orelse return false;
    defer web.release();
    const v3 = web.queryV3() orelse return false;
    defer v3.release();
    const handler = TrySuspendCompletedHandler.create(p.alloc, p) catch return false;
    p.refs += 1;
    defer handler.release();
    if (!v3.trySuspend(@ptrCast(handler))) {
        log.debug("viewer pane {s}: TrySuspend refused to start", .{self.paneId()});
        return false;
    }
    return true;
}

/// `ICoreWebView2TrySuspendCompletedHandler` (T3035).
const TrySuspendCompletedHandler = com.CallbackOwning(
    iface.IID_TrySuspendCompletedHandler,
    onTrySuspendCompleted,
    releasePendingToken,
);

fn onTrySuspendCompleted(p: *Pending, result: com.HRESULT, ok: iface.BOOL) com.HRESULT {
    const self = p.pane orelse return com.S_OK;
    const done = !com.failed(result) and ok != 0;
    self.sleep_gate.suspendCompleted(done);
    log.debug("viewer pane {s}: TrySuspend {s} hr=0x{X:0>8}", .{
        self.paneId(),
        if (done) "suspended" else "declined",
        @as(u32, @bitCast(result)),
    });
    return com.S_OK;
}

/// Renderer-bound work is about to be issued: a page put to sleep while hidden
/// is resumed first, or the work waits on a frozen renderer until somebody
/// shows the pane (T3035). A still-hidden pane goes back to sleep after the
/// delay.
fn wakeForWork(self: *ViewerPane, web: *iface.ICoreWebView2) void {
    const a = self.sleep_gate.work(self.visible);
    if (a.@"resume") {
        resumeWeb(web);
        log.debug("viewer pane {s}: renderer resumed for work while hidden", .{self.paneId()});
    }
    if (a.arm_timer) self.armSuspendTimer();
}

/// Give the pane keyboard focus. Called from the host window's `WM_SETFOCUS`,
/// which the T48 `deferSetFocus` path posts — this never calls `SetFocus`
/// itself, for the same reason nothing else in the app does.
pub fn focus(self: *ViewerPane) void {
    self.focused = true;
    if (self.controller) |c| _ = c.moveFocus(.programmatic);
}

/// Show (or reposition) this pane's unfocused-split dim overlay (T380),
/// mirroring `Surface.showDimOverlay`. The overlay is an owned popup, so DWM
/// composites it above WebView2's own Chromium child windows the same way it
/// sits above a terminal's OpenGL content — a plain child window could not.
/// Called by `Window.updateDimOverlays` through the PaneView arm; takes the
/// allocator as a parameter (the ViewerPane convention) so the host floor
/// stays drivable from a unit test without an `App` or a `Window`.
pub fn showDimOverlay(self: *ViewerPane, alloc: Allocator, color: u32, alpha: u8, batch: ?*?w32.HDWP) void {
    const hwnd = self.hwnd orelse return;
    if (self.dim_overlay == null) {
        // The host window's own module handle; createHostWindow recorded it.
        const hinstance = self.hinstance orelse return;
        self.dim_overlay = DimOverlay.create(
            alloc,
            hwnd,
            hinstance,
            null, // WebView2 presents itself: no composition tree to join
        ) catch |err| {
            log.warn("viewer dim overlay create failed err={}", .{err});
            return;
        };
    }
    _ = self.dim_overlay.?.show(color, alpha, batch);
}

/// Hide this pane's dim overlay if it exists.
pub fn hideDimOverlay(self: *ViewerPane) void {
    if (self.dim_overlay) |d| d.hide();
}

/// Re-check the z-order of this pane's layered popups (T142). The dim overlay
/// is the only one a viewer owns — its banner slot and scrollbar are
/// terminal-only.
pub fn healOverlayZOrders(self: *ViewerPane) void {
    const owner = self.hwnd orelse return;
    if (self.dim_overlay) |d| w32.healOverlayZOrder(d.hwnd, owner);
}

// -------------------------------------------------------------------------
// Navigation
// -------------------------------------------------------------------------

/// The longest location this pane will carry, in UTF-16 units. Chrome's own
/// omnibox limit is 2 MB and no real address comes near either number; the
/// cap exists so navigation can format into a stack buffer at a point (a
/// controller arriving) where there is no allocator and no way to fail.
const location_cap = 4096;

/// Point this pane at `url` and record it as the pane's current location.
///
/// The FIRST location is also the pane's home — where the nav bar's Home
/// button returns to, kept separately from where the user has since navigated
/// (docs/claude/viewers.md's viewer contract, and P12's manifest fields). Later navigations
/// move `location` only.
///
/// Safe before there is a controller: the pane is the one holding this truth,
/// and `adoptController` replays it — the same rule `visible` and `focused`
/// already follow. That is not an edge case here, it is the NORMAL path: a
/// pane is constructed and told where to go long before a browser process
/// finishes starting.
pub fn navigate(self: *ViewerPane, alloc: Allocator, requested: []const u8) Allocator.Error!void {
    // A diff location is CANONICALIZED on the way in (T463): `git-status` and
    // `git-status:` are one location, and `git-diff: main...HEAD ` is the same
    // diff as `git-diff:main...HEAD`. One spelling is what the address bar
    // shows, what `+list --json` reports and what the manifest restores — and
    // the pane compares locations to decide what to re-run.
    var canon_buf: [location_cap]u8 = undefined;
    const url: []const u8 = if (viewer_diff.parse(requested)) |spec|
        (spec.canonicalLocation(&canon_buf) orelse requested)
    else
        requested;

    const dup = try alloc.dupeZ(u8, url);
    if (self.location) |l| alloc.free(l);
    self.location = dup;
    // The document that WAS here is not the document being asked for, so the
    // pane has no completed load again until `onNavigationCompleted` says so.
    // Left stale, a `+reload` arriving during a navigation would re-render the
    // OLD file into the NEW page (T390).
    self.page_loaded = false;
    if (self.home_location == null) {
        self.home_location = alloc.dupeZ(u8, url) catch null;
    }
    self.pushHome();

    // Re-derived on EVERY navigation rather than fixed at construction: the
    // same pane moves between a file and the web over its life (the address
    // bar, an in-page link), and a stale mode would render a website through
    // the markdown template.
    const was_template = self.mode.usesTemplate();
    const was_diff = self.mode == .diff;
    self.setMode(content.modeFor(url));
    // The three diff controls exist only in a diff pane, so the strip's shape
    // moves with the mode (T817).
    self.pushDiffControls();
    // Leaving a diff: the card stops listing files. Symmetrical with the
    // headings rule below, and for the same reason — nothing will arrive to
    // retract a file tree whose diff is gone, so a markdown document opened
    // after a diff would keep the previous pane's changed files down its side.
    if (was_diff and self.mode != .diff) self.dropDiffTree(alloc);
    // Leaving the TEMPLATE — for the web, or for a rendered `.html` page, which
    // the web view loads itself: whatever headings the template last reported
    // are gone with it, and nothing will arrive to clear them, because the
    // bridge only exists in our template. Keying this on `usesTemplate` rather
    // than `isFile` is what keeps a markdown document's table of contents from
    // hanging over the HTML page that replaced it (T601). (`syncCommitted`
    // applies the same rule to BROWSER-initiated moves, where the pane's mode
    // has not flipped yet by the time the commit event lands; this is the
    // pane-initiated half, which flips the mode right here.)
    if (was_template and !self.mode.usesTemplate()) self.clearHeadings(alloc);
    if (self.file_path) |p| alloc.free(p);
    self.file_path = null;
    if (self.mode.isFile()) {
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        if (content.filePath(&buf, url)) |path| {
            self.file_path = try alloc.dupe(u8, path);
        } else {
            log.warn("viewer location is not a usable file path", .{});
        }
    }
    if (self.mode.usesTemplate()) {
        // Remember the file separately from `file_path`: this copy SURVIVES
        // the pane going web, because it is what Back re-renders when the
        // browser walks history onto the template again (T159).
        //
        // A rendered `.html` file is deliberately NOT recorded here (T601,
        // Mac's `fileLocation` note): this field means "the file the TEMPLATE
        // page is holding", and overwriting it with a directly-loaded page
        // would lose the markdown document still sitting behind it in history.
        if (alloc.dupeZ(u8, url)) |copy| {
            if (self.file_location) |l| alloc.free(l);
            self.file_location = copy;
        } else |_| {}
    }
    self.syncHtmlGrant(alloc);

    // Name the pane NOW, from the location alone. A website's real title
    // arrives later over `DocumentTitleChanged`; a file's never does (the
    // template's `<title>` is not the document's name), so in file mode this is
    // the whole answer. Either way the pane is never nameless while it loads —
    // the T383 defect, where a tab read "Ghoztty" for a pane that knew exactly
    // what it was showing.
    self.setTitle(alloc, content.initialTitle(self.mode, url, self.file_path)) catch {};

    // Where a viewer IS is restore state (T90h), so moving it is a layout
    // change in exactly the way a new split is. Routed through `pane_view`
    // rather than `parent_window`: the back-pointer is null until the pane is
    // in a tree, which is both the pre-insert half of its own construction (the
    // insert marks the layout dirty itself) and every unit test.
    if (self.pane_view) |pv| pv.parentWindow().app.markLayoutDirty();

    self.pushAddress();
    self.applyNavigation();
    self.syncWatcher(alloc);
    // A diff's content is a repository, not a file, so its "watcher" is a poll
    // and its first load happens when the template says it is ready (T463).
    self.diff_pushed = false;
    self.syncDiffPoll();
}

/// Re-derive the read grant and the page URL a rendered `.html` file loads
/// from (T601), for a navigation the PANE issued — an open, the address bar,
/// Home, a session restore. Every one of those names a file outright, so the
/// grant is re-derived from it; a navigation the PAGE issued is handled by
/// `syncCommitted`, which keeps the grant it was given.
///
/// Non-fatal throughout: a pane that cannot build a page URL falls back to the
/// template and its error card, which says which file and why, rather than
/// leaving a blank pane behind a silent failure.
fn syncHtmlGrant(self: *ViewerPane, alloc: Allocator) void {
    if (self.html_root) |d| alloc.free(d);
    if (self.html_url) |u| alloc.free(u);
    self.html_root = null;
    self.html_url = null;
    self.html_fallback = false;
    if (self.mode != .html) return;

    const path = self.file_path orelse {
        self.html_fallback = true;
        return;
    };
    // Resolved against the process cwd when it is not already absolute: the
    // grant is a prefix check, and a relative root would match nothing the
    // page asks for. The CLI resolves `--view=` paths already, so this is the
    // belt for a location that reached the pane another way.
    const abs = std.fs.path.resolve(alloc, &.{path}) catch {
        self.html_fallback = true;
        return;
    };
    errdefer alloc.free(abs);

    const dir = content.baseDirectory(abs) orelse {
        alloc.free(abs);
        self.html_fallback = true;
        return;
    };
    const root = alloc.dupe(u8, dir) catch {
        alloc.free(abs);
        self.html_fallback = true;
        return;
    };
    const url = content.pageUrlFor(alloc, root, abs) catch null;
    alloc.free(abs);
    self.html_root = root;
    self.html_url = url orelse {
        self.html_fallback = true;
        return;
    };
    // A file that is not there has no page to load, and the resource handler's
    // 404 would surface as Chromium's own error page. Answer with the pane's
    // card instead, which names the file (`applyNavigation` reads this).
    self.html_fallback = !isReadableFile(path);
    // The pane STATES its grant. This is the only place the decision is made,
    // and the acceptance harness runs on a background desktop where nothing can
    // see a rendered page — so what proves an `.html` file is being rendered
    // rather than shown as source is this line plus the resource requests that
    // follow it, both of which only a page load can produce.
    log.info("viewer html pane={s} page={s} root={s} fallback={}", .{
        self.paneId(),
        self.html_url orelse "",
        root,
        self.html_fallback,
    });
}

fn isReadableFile(path: []const u8) bool {
    const stat = std.fs.cwd().statFile(path) catch return false;
    return stat.kind == .file;
}

/// Point the live-reload watcher at wherever the pane now IS (T391).
///
/// Driven off `navigate` alone, because `navigate` is the only thing that
/// changes `file_path` — a pane that moves from a file to a website stops
/// watching, one that moves the other way starts, and one that re-opens the
/// same file re-arms harmlessly.
///
/// Unlike Mac, nothing else has to call this: `ReadDirectoryChangesW` reports
/// by name within a directory, so an atomic save arrives as a notification for
/// the same basename rather than orphaning the watch (see `viewer_watcher`).
/// There is no equivalent of `reloadNeedsRearm` to drive from the reload path.
fn syncWatcher(self: *ViewerPane, alloc: Allocator) void {
    self.watcher.stop();
    // A document read still out belongs to where the pane WAS (T3224): its
    // completion must not reach the page that replaces it.
    self.document_generation +%= 1;
    // No host window means nothing to post at. That is the pre-`createHostWindow`
    // moment and every unit test that drives a bare pane, both of which want a
    // pane that simply does not watch rather than one that fails to open.
    const hwnd = self.hwnd orelse return;
    // Stopping the watcher is not enough: a notification that arrived within
    // the debounce window has already armed the timer, and a one-shot timer
    // outlives the thread that armed it. Left running it fires against
    // wherever the pane WENT — for a web destination a cache-bypassing
    // re-fetch of a page nobody asked to reload (T400). Leaving a document
    // cancels its pending render, the way Mac's `reloadDebounce?.cancel()`
    // does.
    _ = w32.KillTimer(hwnd, reload_timer_id);
    // Nor may a save owed by, or a stamp taken of, the old document decide
    // anything about the new one (T3037). The baseline is the file as the
    // navigation about to load it finds it.
    self.file_reload_gate.reset();
    const path = self.file_path orelse return;
    self.file_reload_gate.note(self.fileStamp());
    self.watcher.start(alloc, hwnd, WM_APP_VIEWER_RELOAD, path);
}

// -------------------------------------------------------------------------
// Git diff panes (T463; Mac's `refreshDiff` / `pushDiffListing` /
// `pushDiffFile`)
// -------------------------------------------------------------------------

/// The spec this pane is showing, or null when it is not showing a diff.
/// Borrows from `location`.
fn diffSpec(self: *const ViewerPane) ?viewer_diff.Spec {
    if (self.mode != .diff) return null;
    return viewer_diff.parse(self.location orelse return null);
}

/// Start (or restart) the working-tree poll, and stop it everywhere else.
///
/// Only `git-status:` polls: a commit or a range is a fixed pair of trees and
/// re-running it would spend a process every two seconds to redraw the same
/// bytes. Driven from the same places `syncWatcher` is, because it is the same
/// question for a pane whose content is a repository rather than a file.
fn syncDiffPoll(self: *ViewerPane) void {
    const hwnd = self.hwnd orelse return;
    _ = w32.KillTimer(hwnd, diff_timer_id);
    // A tick skipped at the old location is not owed by the new one.
    self.diff_poll_gate.reset();
    if (!self.diffPollsHere()) return;
    // Hidden (T3049): no timer at all. `setVisible(true)` arms it, and the
    // page-ready call asks for the first listing whenever the page loads.
    if (!self.visible) return;
    _ = w32.SetTimer(hwnd, diff_timer_id, diff_poll_ms, null);
}

/// Whether this pane follows a working tree at all, visible or not: a
/// `git-status:` location on a pane that still has a page. A pane that gave
/// up on its page (T3101 / PA-V30: a crash loop, the browser gone) shows an
/// error card that no listing can reach, so polling it would only spend git
/// runs every two seconds for the life of the pane.
fn diffPollsHere(self: *const ViewerPane) bool {
    if (self.state == .failed) return false;
    const spec = self.diffSpec() orelse return false;
    return spec.tracksWorkingTree();
}

/// The pane was shown or hidden (T3049). Hidden, the poll's timer is
/// stopped rather than left to fire and skip - a skipped tick is still a
/// wakeup every two seconds for a pane nobody can see. Shown, it is armed
/// again, and pays once for a poll the hide cost (`hidden_poll.Gate.reveal`).
fn syncDiffPollVisibility(self: *ViewerPane, visible: bool) void {
    const hwnd = self.hwnd orelse return;
    if (!self.diffPollsHere()) return;
    const now = std.time.milliTimestamp();
    if (!visible) {
        _ = w32.KillTimer(hwnd, diff_timer_id);
        self.diff_poll_gate.hide(now);
        log.debug("viewer pane {s}: diff poll stopped (hidden)", .{self.paneId()});
        return;
    }
    _ = w32.SetTimer(hwnd, diff_timer_id, diff_poll_ms, null);
    if (self.diff_poll_gate.reveal(now, diff_poll_ms)) {
        log.debug("viewer pane {s}: diff poll catch-up on show", .{self.paneId()});
        self.refreshDiff();
    }
}

/// Ask git for this pane's file list. Everything below lands later, on
/// `WM_APP_VIEWER_DIFF`.
fn refreshDiff(self: *ViewerPane) void {
    const probe = if (self.diff_probe) |*p| p else return;
    if (self.mode != .diff) return;
    probe.requestListing(self.location orelse return, self.origin_directory);
}

/// The working-tree poll's own ask (T1654). Same question, but a tick that
/// lands while git is already out is dropped rather than queued — see
/// `ViewerDiffProbe.pollListing` for why that distinction is the difference
/// between a pane that polls and a pane that never stops running git.
fn pollDiff(self: *ViewerPane) void {
    const probe = if (self.diff_probe) |*p| p else return;
    if (self.mode != .diff) return;
    probe.pollListing(self.location orelse return, self.origin_directory);
}

/// A listing arrived: push the header, then open a file so the pane is not a
/// summary over an empty page.
fn applyDiffListing(self: *ViewerPane, alloc: Allocator) void {
    const probe = if (self.diff_probe) |*p| p else return;
    const spec = self.diffSpec() orelse return;
    const resolved = probe.resolvedSpec(self.location orelse "") orelse spec;

    var files: usize = 0;
    var additions: u64 = 0;
    var deletions: u64 = 0;
    for (probe.files.items) |f| {
        files += 1;
        additions += f.additions;
        deletions += f.deletions;
    }

    var subtitle_buf: [512]u8 = undefined;
    var message_buf: [512]u8 = undefined;
    var detail_buf: [1024]u8 = undefined;
    var listing: viewer_diff.Listing = .{
        .title = resolved.title(),
        .subtitle = viewer_diff.subtitle(&subtitle_buf, resolved, probe.repo),
        .file_count = files,
        .additions = additions,
        .deletions = deletions,
        .style = self.diffStyle(alloc),
    };
    if (probe.failure) |*f| {
        const view = f.view();
        listing.message = view.title();
        listing.detail = view.detail(&detail_buf);
    } else if (files == 0) {
        listing.message = viewer_diff.emptyMessage(&message_buf, resolved);
    }

    // The acceptance oracle. `+list` cannot see inside a WebView2 and the suite
    // runs on a background desktop, so the GUI's own stderr is where "this pane
    // really rendered this diff" has to be readable (the T633 rule, same shape).
    // `style=` sits BEFORE `status=` because the status text has spaces in it
    // ("Not a git repository") and the acceptance script's match runs to the
    // end of the line — a field after it would be swallowed into the status.
    log.info("viewer diff pane={s} spec={s} repo={s} files={d} +{d} -{d} style={s} status={s}", .{
        self.paneId(),
        self.location orelse "",
        probe.repo orelse "<none>",
        files,
        additions,
        deletions,
        listing.style.wire(),
        listing.message orelse "ok",
    });

    const js = viewer_diff.setDiffListingCall(alloc, listing) catch return;
    defer alloc.free(js);
    self.executeScript(alloc, js);

    // Nothing to open, and nothing to keep: a pane whose diff emptied out must
    // not keep claiming to be showing a file that left it.
    if (files == 0) {
        if (self.diff_file) |f| alloc.free(f);
        self.diff_file = null;
        self.rebuildDiffTree(alloc, true);
        return;
    }
    self.openDiffFile(alloc, self.reselectDiffFile(), null);

    // The side panel lists the same files this listing counts, so it is
    // rebuilt from the same answer rather than from a second read of the probe
    // later (T464) - and AFTER the file has been chosen, so the card's very
    // first paint already has its selection rather than acquiring one a
    // moment later.
    self.rebuildDiffTree(alloc, true);
}

/// Which file the page should be showing after a refresh: the same one when it
/// is still in the diff (a poll must not yank the reader somewhere else), else
/// the first — the pane has no file tree yet, so the first file is what makes a
/// freshly-opened diff show a diff rather than "select a file".
fn reselectDiffFile(self: *const ViewerPane) usize {
    const probe = if (self.diff_probe) |*p| p else return 0;
    const want = self.diff_file orelse return 0;
    for (probe.files.items, 0..) |f, i| {
        if (std.mem.eql(u8, f.path, want)) return i;
    }
    return 0;
}

/// Ask git for one file's patch, remembering which file that is.
fn openDiffFile(self: *ViewerPane, alloc: Allocator, index: usize, scroll_to: ?[]const u8) void {
    const probe = if (self.diff_probe) |*p| p else return;
    if (index >= probe.files.items.len) return;
    const entry = probe.files.items[index];

    if (self.diff_file) |f| alloc.free(f);
    self.diff_file = alloc.dupe(u8, entry.path) catch null;

    // A binary file never gets a patch; say so immediately rather than spawning
    // a git process that will produce nothing useful (Mac's `loadDiffPatch`).
    if (entry.binary) {
        self.pushDiffFile(alloc, entry, null, scroll_to);
        return;
    }
    probe.requestPatch(self.location orelse return, index, scroll_to);
}

/// A patch arrived (or was skipped): put it on screen.
fn applyDiffPatch(self: *ViewerPane, alloc: Allocator) void {
    const probe = if (self.diff_probe) |*p| p else return;
    const path = probe.patch_path orelse return;
    // The patch has exactly one reader, this push, so its bytes (up to 8 MB)
    // go once the page has them rather than sitting until the next patch or
    // the pane closes (T3039). `patch_path` stays: it is what says a patch
    // arrived for this file.
    defer probe.releasePatchBytes();
    for (probe.files.items) |entry| {
        if (!std.mem.eql(u8, entry.path, path)) continue;
        // Where the request asked to land (T3535): `last` when Previous change
        // rolled back into this file, so it enters at its last hunk like Mac.
        self.pushDiffFile(alloc, entry, probe.patch, probe.patch_scroll);
        return;
    }
}

fn pushDiffFile(
    self: *ViewerPane,
    alloc: Allocator,
    entry: ViewerDiffProbe.Entry,
    patch: ?[]const u8,
    scroll_to: ?[]const u8,
) void {
    // `scroll=` is where the page was told to land (`-` = top), the oracle
    // viewer-diff.ps1 reads for Previous change rolling into a file (T3535).
    log.info("viewer diff pane={s} file={s} status={s} patch={d} scroll={s}", .{
        self.paneId(),
        entry.path,
        entry.status.letter(),
        (patch orelse "").len,
        scroll_to orelse "-",
    });
    // Straight into UTF-16 with one presized buffer: the patch can be 8 MB,
    // and building UTF-8 then widening held four copies of it (T3039).
    const js = viewer_diff.setDiffFileCallUtf16(alloc, .{
        .path = entry.path,
        .old_path = entry.old_path,
        .status = entry.status,
        .origin = entry.origin,
        .additions = entry.additions,
        .deletions = entry.deletions,
        .binary = entry.binary,
        .language = content.highlightLanguage(content.extension(entry.path)) orelse "",
        .patch = patch orelse "",
        .scroll_to = scroll_to,
    }) catch |err| {
        log.warn("could not build the viewer diff script for {s}: {s}", .{ entry.path, @errorName(err) });
        return;
    };
    defer alloc.free(js);
    self.executeScriptWide(alloc, js);
}

/// The diff worker landed. The ONLY place its answer is read, and it runs on
/// the GUI thread — which is what lets the page be driven straight from it.
fn completeDiff(self: *ViewerPane, alloc: Allocator) void {
    const probe = if (self.diff_probe) |*p| p else return;
    switch (probe.complete()) {
        .none => return,
        .listing => {
            // A poll that found nothing new redraws nothing: re-pushing an
            // identical listing would reset the page's scroll every two
            // seconds. `complete` compared the lists itself (T3048).
            if (probe.listing_changed or !self.diff_pushed) {
                self.diff_pushed = true;
                self.applyDiffListing(alloc);
            }
        },
        .patch => self.applyDiffPatch(alloc),
        // A poll whose fingerprint matched what is on screen (T3038). The
        // line is the acceptance's spawns-per-tick oracle (viewer-diff.ps1).
        .unchanged => log.debug("viewer diff poll pane={s} unchanged={d} git={d}", .{
            self.paneId(),
            probe.unchanged_polls,
            probe.git_processes,
        }),
    }
    probe.drainDeferred(self.location orelse "", self.origin_directory);
}

/// Everything a freshly-created viewer pane is opened WITH. One struct rather
/// than a growing parameter list because all three values travel together
/// through the same three call sites (`+new-window --view`, `+split --view`,
/// and session restore), and only restore ever sets the last two.
///
/// Strings are BORROWED for the duration of the open call; the pane dupes what
/// it keeps.
pub const Open = struct {
    /// Where to navigate. Required.
    location: []const u8,

    /// Override for the pane's home (the Home button's target). Null ⇒ the
    /// first `navigate` sets home from `location`, which is what a NEW pane
    /// wants. Restore passes the recorded home, because a restored pane's
    /// location may be somewhere it navigated to later and re-homing it there
    /// would quietly lose where it started (T90h).
    home_location: ?[]const u8 = null,

    /// The directory the pane was opened from (`--working-directory`).
    origin_directory: ?[]const u8 = null,

    /// The pane id to ADOPT instead of the freshly generated one (T591): the
    /// session-layout manifest's recorded id for the viewer leaf this pane is
    /// restoring. A terminal leaf already gets this through
    /// `Surface.Overrides.pane_id` (T113); without the viewer twin a document
    /// or web pane comes back from every relaunch under a NEW id, so a script
    /// or agent holding `--target=<id>` silently stops finding it. Borrowed for
    /// the open call only (copied into the pane's own buffer); a malformed
    /// value is ignored and the generated id stands. Null ⇒ keep the generated
    /// one, which is what every non-restore open path wants.
    pane_id: ?[]const u8 = null,

    /// The parked `window.open()` this pane is being built to adopt (T163).
    /// Non-null ONLY on the popup path. The pane takes its own reference on it
    /// and answers it when its controller arrives; until then it must not
    /// navigate. Every other open path leaves this null and navigates normally.
    popup: ?*PopupRequest = null,
};

/// Apply the non-location half of an `Open` — the two values `navigate` cannot
/// derive. Call AFTER `navigate`, so the home override lands on top of the home
/// that navigation seeds rather than under it.
///
/// Non-fatal: a pane that fails to record its home still shows its content, so
/// this degrades to "Home returns to where you are" rather than failing the
/// open. Same rule `navigate` already applies to its own home seed.
pub fn applyOpenMetadata(self: *ViewerPane, alloc: Allocator, opts: Open) void {
    if (opts.home_location) |home| {
        if (alloc.dupeZ(u8, home)) |dup| {
            if (self.home_location) |l| alloc.free(l);
            self.home_location = dup;
        } else |_| log.warn("viewer home location could not be recorded", .{});
        self.pushHome();
    }
    if (opts.origin_directory) |dir| {
        if (alloc.dupe(u8, dir)) |dup| {
            if (self.origin_directory) |d| alloc.free(d);
            self.origin_directory = dup;
        } else |_| log.warn("viewer origin directory could not be recorded", .{});
    }
}

fn applyNavigation(self: *ViewerPane) void {
    const c = self.controller orelse return;
    // A re-hosted page (T4099) goes back to the address it was SHOWING - a
    // site the user followed a link to - not the one the pane opened with.
    const resumed = self.rehost_url;
    self.rehost_url = null;
    defer if (resumed) |u| if (self.pending) |p| p.alloc.free(u);
    // A file-mode pane navigates to the BUNDLED TEMPLATE, not to the file: the
    // file's bytes arrive afterwards through `window.__viewer` (T90a design
    // §6). Navigating to the file itself would hand markdown to Chromium's
    // plain-text viewer, which is the "renders as raw text" defect the whole
    // offline renderer exists to avoid.
    // A rendered `.html` file is the exception: the web view loads the PAGE
    // itself, from its own virtual host, so its CSS, scripts, images and fonts
    // run exactly as they would if it were served (T601). The fallback is the
    // template, whose error card is the only thing that can name a file that
    // could not be read.
    const loc: []const u8 = if (resumed) |u|
        u
    else if (self.mode == .html)
        (if (self.html_fallback) content.page_url else self.html_url orelse content.page_url)
    else if (self.mode.usesTemplate())
        content.page_url
    else
        self.location orelse return;
    // UTF-16 units never outnumber UTF-8 bytes (a 4-byte sequence becomes two
    // units, every shorter one becomes a single unit), so a length check on the
    // input is a real bound on the output — not the after-the-fact check that
    // would already have overrun.
    if (loc.len >= location_cap) {
        log.warn("viewer location is too long to navigate to ({d} bytes)", .{loc.len});
        return;
    }
    var buf: [location_cap]u16 = undefined;
    const len = std.unicode.utf8ToUtf16Le(&buf, loc) catch {
        log.warn("viewer location is not valid UTF-8", .{});
        return;
    };
    buf[len] = 0;
    const web = c.coreWebView() orelse return;
    defer web.release();
    self.wakeForWork(web);
    // Claimed BEFORE the call, in case the runtime ever raises the event
    // inside it, and given back if no navigation was started at all (T825).
    self.self_nav_pending +|= 1;
    if (!web.navigate(buf[0..len :0])) {
        self.self_nav_pending -|= 1;
        log.warn("Navigate failed for this pane", .{});
    }
}

/// `ICoreWebView2NewWindowRequestedEventHandler`: `window.open()` and
/// `target=_blank`.
///
/// Its context is the pane's `Pending` token, not the pane — an event handler
/// outlives the pane that registered it, and the token is the codebase's
/// existing answer to that (`com.CallbackOwning` is what lets it give the
/// reference back when the runtime finally drops the object).
const NewWindowRequestedHandler = com.CallbackOwning(
    iface.IID_NewWindowRequestedHandler,
    onNewWindowRequested,
    releasePendingToken,
);

pub fn releasePendingToken(p: *Pending) void {
    p.release();
}

/// A popup this app has agreed to ADOPT, parked on a WebView2 deferral until
/// the window that will host it has a web view of its own (T163).
///
/// The whole point of the type is that the answer is owed exactly once. A
/// deferral that is never completed hangs the calling script's `window.open()`
/// forever, and a `NewWindowRequested` that completes with neither a
/// `NewWindow` nor `Handled` lets the runtime open a chrome-less window we do
/// not own — so the request has to survive every path out of the creation
/// chain, including the ones that fail. It is therefore REFCOUNTED, on the same
/// two-owner model `Pending` uses: the trampoline that starts the window holds
/// one reference, the pane it hands the request to takes a second, and whoever
/// drops the last one answers the page.
pub const PopupRequest = struct {
    args: *iface.ICoreWebView2NewWindowRequestedEventArgs,
    deferral: *iface.ICoreWebView2Deferral,
    alloc: Allocator,
    refs: u8,

    /// Whether the runtime has been told what to do. Answering twice is not a
    /// contract WebView2 defines, so the second attempt is dropped rather than
    /// explored.
    answered: bool = false,

    /// Take the args and a deferral off a live event. Null when the runtime
    /// refuses the deferral or we cannot allocate — the caller then falls back
    /// to the synchronous answer, which is always available.
    fn take(
        alloc: Allocator,
        args: *iface.ICoreWebView2NewWindowRequestedEventArgs,
    ) ?*PopupRequest {
        const self = alloc.create(PopupRequest) catch return null;
        // Order matters: the deferral is what can fail, so nothing is retained
        // until it is in hand.
        const deferral = args.getDeferral() orelse {
            alloc.destroy(self);
            return null;
        };
        args.addRef();
        self.* = .{
            .args = args,
            .deferral = deferral,
            .alloc = alloc,
            .refs = 1,
        };
        return self;
    }

    /// Take a second reference. Called by `Window.createViewerPane` as it hands
    /// the request to the pane that will answer it.
    pub fn retain(self: *PopupRequest) void {
        self.refs += 1;
    }

    /// Give the parked request `web` as its window. Idempotent, and it does NOT
    /// free — `release` is what ends the object's life, so a pane that answers
    /// early still holds its reference until it lets go.
    fn answer(self: *PopupRequest, web: ?*iface.ICoreWebView2) void {
        if (self.answered) return;
        self.answered = true;
        if (web) |w| {
            // `Handled` was already set by the handler, unconditionally, so a
            // failure HERE degrades to `window.open()` returning null rather
            // than to a rogue WebView2 window.
            if (!self.args.setNewWindow(w)) {
                log.warn("put_NewWindow failed; the popup will not open", .{});
            }
        }
        if (!self.deferral.complete()) {
            log.warn("popup deferral Complete failed; the opener may hang", .{});
        }
    }

    /// Drop one reference. The last one out answers the page — with nothing, if
    /// nobody managed to build a window — because a request that is simply
    /// dropped is a script waiting forever.
    fn release(self: *PopupRequest) void {
        std.debug.assert(self.refs > 0);
        self.refs -= 1;
        if (self.refs != 0) return;
        self.answer(null);
        self.deferral.release();
        self.args.release();
        self.alloc.destroy(self);
    }
};

/// Everything the popup trampoline needs to build the window. One struct
/// because it travels through a function POINTER — see `open_popup_window` for
/// why that indirection is load-bearing — and a pointer type with six
/// parameters is unreadable at both ends.
pub const PopupOpen = struct {
    /// The parked request. The trampoline consumes exactly one reference on it,
    /// whether or not it manages to build anything.
    req: *PopupRequest,
    /// Where the popup is going. Borrowed for the duration of the call.
    location: []const u8,
    /// The opener's origin directory, inherited so the popup resolves the same
    /// repo its opener does (Mac passes its `originDirectory` the same way).
    /// Borrowed.
    origin_directory: ?[]const u8,
    /// The size `window.open(…, "width=…,height=…")` asked for, in physical
    /// pixels, or null when it asked for none.
    size: ?PopupSize,
};

/// Re-exported so `Window.InitOptions` can name the type without importing the
/// pure module: the popup size travels from here to there and nowhere else.
pub const PopupSize = viewer_popup.Size;

/// What the runtime said about each popup's gesture, for the live test to read
/// back: the FIRST popup of a run and the most recent one. The claim the T860
/// gate rests on is a runtime behavior — that a page opening a window on its own
/// is not a user gesture — so it is asserted against the live runtime rather
/// than assumed. (The pair is deliberate: `ExecuteScript` DOES carry a transient
/// gesture, so a test that drives a popup through it measures the opposite of
/// what a page's own script does. That is what the second slot records.)
var first_popup_user_initiated: ?bool = null;
var last_popup_user_initiated: ?bool = null;

/// Test seam for the Ctrl escape hatch's keyboard read.
///
/// Null in production, where the answer comes from `GetAsyncKeyState` — the
/// whole desktop's keyboard. That is exactly why the seam exists: a live popup
/// test asserting where a popup GOES cannot have its answer decided by whatever
/// the person at the machine is typing, which is the ~13% flake T860 was filed
/// for. What Ctrl does to the routing is a decision, and decisions are checked
/// in `viewer_popup`'s own tests, where both states are reachable on purpose.
///
/// Since T926 it answers Shift as well: the link out of a live page takes the
/// banner's whole modifier scheme, and Ctrl+Shift is half of it.
var mods_probe: ?*const fn () LinkMods = null;

/// The two modifiers a link click is routed by.
pub const LinkMods = struct { ctrl: bool = false, shift: bool = false };

/// Ctrl and Shift as held on the keyboard RIGHT NOW. WebView2 puts no modifier
/// state on its navigation or popup args — there is no win32 analog of
/// `navigationAction.modifierFlags` — so they are read off the keyboard.
/// `GetAsyncKeyState`, not `GetKeyState`: the latter answers for the message
/// this thread is currently dispatching, which is a browser-process message
/// here and not the click at all. That read is the whole desktop's keyboard,
/// so every caller pairs it with a user gesture before it counts (T860).
pub fn heldLinkMods() LinkMods {
    if (mods_probe) |probe| return probe();
    const down: i16 = @bitCast(@as(u16, 0x8000));
    return .{
        .ctrl = (w32.GetAsyncKeyState(w32.VK_CONTROL) & down) != 0,
        .shift = (w32.GetAsyncKeyState(w32.VK_SHIFT) & down) != 0,
    };
}

fn onNewWindowRequested(
    p: *Pending,
    sender: ?*iface.ICoreWebView2,
    args: ?*iface.ICoreWebView2NewWindowRequestedEventArgs,
) com.HRESULT {
    const a = args orelse return com.S_OK;

    // Handled FIRST, and unconditionally: whatever else goes wrong below, a
    // popup must not open a chrome-less WebView2 window we do not own and
    // cannot close. Every other path in this function is then free to fail into
    // "the popup does not open", which a script sees as `window.open()`
    // returning null — a documented outcome, unlike a stray browser window.
    _ = a.setHandled(true);

    // A pane that is already gone does not get to open windows or browser tabs:
    // the token outlives it precisely so this check can be made.
    const self = p.pane orelse return com.S_OK;
    if (pane_links.suppressParkedAction(self, "popup")) return com.S_OK;

    // The URI, as UTF-8, for the decision and for the window that may follow.
    //
    // Three outcomes, and they are deliberately not the same one:
    //   - no URI at all ⇒ Mac's nil URL, which keeps the popup here;
    //   - a URI we cannot REPRESENT — too long for the buffer, or not decodable
    //     — goes straight to the shell in its original UTF-16, which is exactly
    //     what this handler did before T163. Nothing is lost by not reasoning
    //     about it, and the alternative (adopting it as a blank pane) would
    //     silently drop the destination the page asked for.
    //   - anything else gets the real decision below.
    //
    // The length guard is the load-bearing half: UTF-8 needs up to 3 bytes per
    // UTF-16 unit, and `utf16LeToUtf8` writes into the destination without
    // bounds-checking it — an overrun here is a crash inside a COM callback,
    // with the browser process blocked on us.
    var uri_buf: [location_cap]u8 = undefined;
    var too_long = false;
    const uri: ?[]const u8 = uri: {
        const raw = a.uriRaw() orelse break :uri null;
        defer w32.CoTaskMemFree(@ptrCast(raw));
        const wide = std.mem.span(raw);
        if (wide.len * 3 > uri_buf.len) {
            log.warn("popup URI is too long to route ({d} units); handing it to the shell", .{wide.len});
            too_long = true;
            // Same rule as `shellOpen` (T594): a test binary never reaches the
            // shell. This branch bypasses the sink-guarded router by design, so
            // it needs the guard of its own.
            if (builtin.is_test) {
                log.err("test build refused to shell-open a too-long popup URI", .{});
            } else _ = w32.ShellExecuteW(
                null,
                std.unicode.utf8ToUtf16LeStringLiteral("open"),
                raw,
                null,
                null,
                w32.SW_SHOW,
            );
            break :uri null;
        }
        // All or nothing (T990): the explicit guard above already refused
        // anything that cannot fit, and half a URI routes to the wrong place.
        const len = utf16_text.toUtf8AllOrNothing(&uri_buf, wide);
        if (len == 0 and wide.len > 0) break :uri null; // malformed, as before
        break :uri uri_buf[0..len];
    };
    if (too_long) return com.S_OK;

    // The Ctrl escape hatch, read off the keyboard (see `heldLinkMods`).
    const mods = heldLinkMods();
    const ctrl_held = mods.ctrl;

    // …and that read is the whole desktop's keyboard, not this page's event, so
    // it only counts when a user gesture asked for the popup at all. Mac gets
    // that pairing for free (the modifier IS part of the navigation action);
    // here it is the difference between an escape hatch and a coin flip decided
    // by whatever the user is typing in another app (T860).
    const user_initiated = a.isUserInitiated();
    if (ctrl_held and !user_initiated) {
        log.warn("popup: Ctrl is down but no user gesture asked for this popup; routing normally", .{});
    }
    if (builtin.is_test) {
        if (first_popup_user_initiated == null) first_popup_user_initiated = user_initiated;
        last_popup_user_initiated = user_initiated;
    }

    // A Ctrl-click on a link OUT of a live page is not a popup at all (T926):
    // Chromium reports it as a new-tab request, and on Mac the same click is a
    // navigation that takes the banner's modifier scheme. So it goes where that
    // scheme says — Ctrl a side pane, Ctrl+Shift a window of its own — instead
    // of being adopted as a popup window whatever the Shift key says.
    if (uri) |u| if (self.mode.isLivePage()) {
        const cross_site = crossSite: {
            const page = sourceUtf8(p.alloc, sender) orelse break :crossSite false;
            defer p.alloc.free(page);
            break :crossSite content.classifyLink(self.mode, page, u) == .browser;
        };
        if (viewer_popup.modifiedLivePageLink(self.mode.isLivePage(), cross_site, ctrl_held, user_initiated)) {
            self.routeLivePageLink(p.alloc, u, mods);
            return com.S_OK;
        }
    };

    switch (viewer_popup.destination(uri, ctrl_held, user_initiated)) {
        .default_browser => {
            // Non-null by construction: `destination` only ever routes a
            // readable http(s) URI here.
            const u = uri orelse return com.S_OK;
            self.openExternal(p.alloc, u);
        },
        .ghoztty_command => {
            // Non-null by construction, same as the browser arm. Nothing is
            // adopted and no deferral is taken: the popup simply does not open,
            // which is what `window.open()` returning null already means to a
            // script — and the link does its one job instead (T695).
            const u = uri orelse return com.S_OK;
            self.focusLinkTarget(u);
        },
        .ghoztty_window => self.adoptPopup(p.alloc, a, uri),
    }
    return com.S_OK;
}

/// Turn a `window.open()` into a real ghoztty window whose single pane IS the
/// popup (T163).
///
/// The mechanism is the whole point and it is not "open a window at the same
/// URL": the runtime must be handed a web view WE created, which it then
/// navigates itself. That is what preserves `window.opener` and therefore
/// `window.close()` — a view we navigated ourselves is a different window as
/// far as the opening script is concerned, and both would be dead. Since our
/// web view is created asynchronously, the request is parked on a deferral
/// until it exists.
fn adoptPopup(
    self: *ViewerPane,
    alloc: Allocator,
    args: *iface.ICoreWebView2NewWindowRequestedEventArgs,
    uri: ?[]const u8,
) void {
    // No trampoline installed means there is nowhere to put a window, so the
    // popup does not open. `Handled` is already true, so nothing leaks out.
    const open_window = self.open_popup_window orelse return;

    const req = PopupRequest.take(alloc, args) orelse {
        log.warn("could not defer the popup; it will not open", .{});
        return;
    };
    // The trampoline's own reference. Released unconditionally on the way out —
    // if the window came up, the pane took a second one and this is not the last.
    defer req.release();

    // A popup that named no URL is the blank page its script writes into, which
    // is exactly what `--view=about:blank` opens (docs/claude/viewers.md's blank browser
    // pane). Naming it here rather than leaving the location empty is what
    // gives the pane a title and an address before WebView2 navigates it.
    const location = if (uri) |u| u else content.blank_page;

    open_window(self, .{
        .req = req,
        .location = location,
        .origin_directory = self.origin_directory,
        .size = self.popupSize(args),
    });
}

/// The size the opener asked for, in physical pixels for THIS pane's monitor.
/// Null when it asked for none, which is a window at the ordinary default.
fn popupSize(self: *ViewerPane, args: *iface.ICoreWebView2NewWindowRequestedEventArgs) ?PopupSize {
    const features = args.windowFeatures() orelse return null;
    defer features.release();
    return viewer_popup.requestedSize(
        features.hasSize(),
        features.width(),
        features.height(),
        self.scale,
    );
}

/// `ICoreWebView2WindowCloseRequestedEventHandler`: the page called
/// `window.close()` — Mac's `webViewDidClose` (T163).
const WindowCloseRequestedHandler = com.CallbackOwning(
    iface.IID_WindowCloseRequestedHandler,
    onWindowCloseRequested,
    releasePendingToken,
);

fn onWindowCloseRequested(
    p: *Pending,
    sender: ?*iface.ICoreWebView2,
    args: ?*anyopaque,
) com.HRESULT {
    _ = sender;
    _ = args; // the event carries nothing at all
    const self = p.pane orelse return com.S_OK;
    if (pane_links.suppressParkedAction(self, "close")) return com.S_OK;
    const hwnd = self.hwnd orelse return com.S_OK;
    // Posted, never done here: closing the pane destroys this very controller,
    // and the browser process is synchronously blocked inside this call.
    _ = w32.PostMessageW(hwnd, WM_APP_VIEWER_CLOSE, 0, 0);
    return com.S_OK;
}

// -------------------------------------------------------------------------
// The page bridge (T375, design P1/P2)
// -------------------------------------------------------------------------

/// `ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler`. It has
/// nothing to do on success — the script is installed either way — but the slot
/// is not optional: the runtime dereferences the handler to hand back the
/// script's id, so a null there is a crash in someone else's process.
const AddScriptCompletedHandler = com.CallbackOwning(
    iface.IID_AddScriptCompletedHandler,
    onAddScriptCompleted,
    releasePendingToken,
);

fn onAddScriptCompleted(p: *Pending, result: com.HRESULT, id: ?[*:0]const u16) com.HRESULT {
    _ = p;
    _ = id;
    // Only the failure is worth a word. A page that loads without the blob
    // still renders; it just has no selection toolbar and posts nothing back,
    // which is a degradation the user can see and a log line can explain.
    if (com.failed(result)) log.warn(
        "AddScriptToExecuteOnDocumentCreated failed hr=0x{X:0>8}; no quoting in this pane",
        .{@as(u32, @bitCast(result))},
    );
    return com.S_OK;
}

/// `ICoreWebView2WebMessageReceivedEventHandler`: everything the page posts
/// through the shim. Carries the `Pending` token for the same reason the
/// new-window handler does — an event handler outlives the pane.
const WebMessageReceivedHandler = com.CallbackOwning(
    iface.IID_WebMessageReceivedHandler,
    onWebMessageReceived,
    releasePendingToken,
);

fn onWebMessageReceived(
    p: *Pending,
    sender: ?*iface.ICoreWebView2,
    args: ?*iface.ICoreWebView2WebMessageReceivedEventArgs,
) com.HRESULT {
    _ = sender;
    const a = args orelse return com.S_OK;
    // A pane that is already gone does not get to act on its page's messages.
    const self = p.pane orelse return com.S_OK;
    self.wait_progress +%= 1;

    const parsed = decodeMessage(p.alloc, a) orelse return com.S_OK;
    defer parsed.deinit();
    self.applyMessage(p.alloc, parsed.message);
    return com.S_OK;
}

/// One posted message, read off the event args and parsed. Shared by the
/// top-level page's event and every iframe's, which carry the same args type.
fn decodeMessage(
    alloc: Allocator,
    a: *iface.ICoreWebView2WebMessageReceivedEventArgs,
) ?bridge.Parsed {
    const raw = a.jsonRaw() orelse return null;
    // The runtime allocated it on the COM heap; we free it on ours.
    defer w32.CoTaskMemFree(@ptrCast(raw));

    // The JSON is UTF-16 and everything downstream is UTF-8. A payload that is
    // not valid UTF-16 came from a page, not from us, so it is dropped rather
    // than fatal.
    const utf8 = std.unicode.utf16LeToUtf8Alloc(alloc, std.mem.span(raw)) catch return null;
    defer alloc.free(utf8);
    return bridge.parse(alloc, utf8);
}

// -------------------------------------------------------------------------
// Iframes (T928)
//
// WebView2 delivers an iframe's `postMessage` to the FRAME's own event, not
// the web view's, so the link menu inside an iframe needs every frame found
// and subscribed. `FrameCreated` on the web view reports the page's own
// iframes; the same event on a frame (`ICoreWebView2Frame7`) reports an iframe
// inside that one. Both land in `adoptFrame`.
// -------------------------------------------------------------------------

const FrameCreatedHandler = com.CallbackOwning(
    frame_iface.IID_FrameCreatedHandler,
    onFrameCreated,
    releasePendingToken,
);

const ChildFrameCreatedHandler = com.CallbackOwning(
    frame_iface.IID_FrameChildFrameCreatedHandler,
    onChildFrameCreated,
    releasePendingToken,
);

const FrameMessageHandler = com.CallbackOwning(
    frame_iface.IID_FrameWebMessageReceivedHandler,
    onFrameMessage,
    releasePendingToken,
);

fn onFrameCreated(
    p: *Pending,
    sender: ?*iface.ICoreWebView2,
    args: ?*frame_iface.ICoreWebView2FrameCreatedEventArgs,
) com.HRESULT {
    _ = sender;
    const self = p.pane orelse return com.S_OK;
    const frame = (args orelse return com.S_OK).frame() orelse return com.S_OK;
    self.adoptFrame(p.alloc, frame);
    return com.S_OK;
}

fn onChildFrameCreated(
    p: *Pending,
    sender: ?*frame_iface.ICoreWebView2Frame,
    args: ?*frame_iface.ICoreWebView2FrameCreatedEventArgs,
) com.HRESULT {
    _ = sender;
    const self = p.pane orelse return com.S_OK;
    const frame = (args orelse return com.S_OK).frame() orelse return com.S_OK;
    self.adoptFrame(p.alloc, frame);
    return com.S_OK;
}

/// What an iframe posts. The link menu, and ONLY the link menu: a subframe is
/// content this pane did not render, so it does not get to set the table of
/// contents or anything else the pane acts on — the injected `subframe_js`
/// never sends those, and a page that uses the bridge directly gets them
/// dropped here.
fn onFrameMessage(
    p: *Pending,
    sender: ?*frame_iface.ICoreWebView2Frame,
    args: ?*iface.ICoreWebView2WebMessageReceivedEventArgs,
) com.HRESULT {
    _ = sender;
    const a = args orelse return com.S_OK;
    const self = p.pane orelse return com.S_OK;
    self.wait_progress +%= 1;

    const parsed = decodeMessage(p.alloc, a) orelse return com.S_OK;
    defer parsed.deinit();
    switch (parsed.message) {
        .link_menu => |href| {
            log.info("viewer frame linkMenu pane={s}", .{self.paneId()});
            self.armLinkMenu(p.alloc, href);
        },
        else => {},
    }
    return com.S_OK;
}

/// Take a reference on a new iframe and subscribe to it. `frame` arrives owned
/// (the args' getter AddRefs), and this either keeps it or releases it.
///
/// Every step is best-effort, and the degrade is always the same one: that
/// frame's links keep WebView2's own menu, which is what every iframe had
/// before T928.
fn adoptFrame(self: *ViewerPane, alloc: Allocator, frame: *frame_iface.ICoreWebView2Frame) void {
    self.pruneFrames();

    const msg = self.frame_message_handler orelse {
        frame.release();
        return;
    };
    const v2 = frame.queryV2() orelse {
        frame.release();
        return;
    };
    const subscribed = v2.addWebMessageReceived(@ptrCast(msg));
    v2.release();
    if (!subscribed) {
        log.warn("iframe add_WebMessageReceived failed pane={s}", .{self.paneId()});
        frame.release();
        return;
    }

    // Its own iframes, on a runtime new enough to report them.
    if (self.child_frame_handler) |child| {
        if (frame.queryV7()) |v7| {
            defer v7.release();
            _ = v7.addFrameCreated(@ptrCast(child));
        }
    }

    self.frames.append(alloc, frame) catch {
        frame.release();
        return;
    };
    log.info("viewer frame adopted pane={s} live={d}", .{ self.paneId(), self.frames.items.len });
}

/// Drop our reference on every frame that has left the page.
fn pruneFrames(self: *ViewerPane) void {
    var i: usize = 0;
    while (i < self.frames.items.len) {
        const f = self.frames.items[i];
        if (f.isDestroyed()) {
            f.release();
            _ = self.frames.swapRemove(i);
        } else i += 1;
    }
}

/// Pane teardown: the three handlers and every frame reference.
fn releaseFrames(self: *ViewerPane, alloc: Allocator) void {
    if (self.frame_created_handler) |h| {
        h.release();
        self.frame_created_handler = null;
    }
    if (self.child_frame_handler) |h| {
        h.release();
        self.child_frame_handler = null;
    }
    if (self.frame_message_handler) |h| {
        h.release();
        self.frame_message_handler = null;
    }
    for (self.frames.items) |f| f.release();
    self.frames.deinit(alloc);
    self.frames = .empty;
}

/// Install the subframe blob and start hearing about iframes (T928). Called
/// from `subscribeBridge`, so it shares that function's before-the-first-
/// navigation contract, and it is non-fatal in the same way: a runtime without
/// `ICoreWebView2_4` has no iframe menu, which is where every pane was before.
fn subscribeFrames(self: *ViewerPane, web: *iface.ICoreWebView2) void {
    const p = self.pending orelse return;
    const alloc = p.alloc;

    const v4 = frame_iface.queryV4(web) orelse {
        log.info("runtime has no ICoreWebView2_4; iframe links keep the browser menu", .{});
        return;
    };
    defer v4.release();

    // The message handler first: a frame reported before it existed would be
    // adopted with nothing to subscribe it to.
    const msg = FrameMessageHandler.create(alloc, p) catch return;
    p.refs += 1;
    self.frame_message_handler = msg;

    if (ChildFrameCreatedHandler.create(alloc, p)) |child| {
        p.refs += 1;
        self.child_frame_handler = child;
    } else |_| {}

    const created = FrameCreatedHandler.create(alloc, p) catch return;
    p.refs += 1;
    self.frame_created_handler = created;
    if (!v4.addFrameCreated(@ptrCast(created))) {
        log.warn("add_FrameCreated failed; iframe links keep the browser menu", .{});
        return;
    }

    // Only once frames can actually be heard from: a subframe copy of links.js
    // with no subscription behind it would suppress the browser's menu and
    // open nothing.
    const wide = std.unicode.utf8ToUtf16LeAllocZ(alloc, bridge.subframe_js) catch return;
    defer alloc.free(wide);
    const handler = AddScriptCompletedHandler.create(alloc, p) catch return;
    p.refs += 1;
    defer handler.release();
    if (!web.addScriptToExecuteOnDocumentCreated(wide.ptr, @ptrCast(handler))) {
        log.warn("subframe script was refused; iframe links keep the browser menu", .{});
    }
}

/// Act on one parsed page message. Split out from the COM callback so it is
/// reachable from a unit test without a browser process.
fn applyMessage(self: *ViewerPane, alloc: Allocator, message: bridge.Message) void {
    switch (message) {
        .headings => |items| self.setHeadings(alloc, items),
        .active => |id| self.setActiveHeading(alloc, id),
        // Mac 51905d81f removed the Quote toolbar and the composer it filed
        // into (T3961/T3962); nothing win32 injects posts one any more, and a
        // page that posts one directly is ignored. The parse stays for GTK.
        .quote => {},
        .link_menu => |href| self.armLinkMenu(alloc, href),
        .image => |img| self.applyImageMessage(alloc, img),
        .find => |f| self.applyFindMessage(f),
        .diff_nav_overflow => |forward| self.diffNavOverflow(alloc, forward),
        .page_background => |bg| self.setPageBackground(bg),
    }
}

/// Take the page's reported canvas colour (T1990) and, when it moved, have the
/// window repaint the card around this pane in it. A translucent root is laid
/// over the browser's white, the way the browser itself composites it.
fn setPageBackground(self: *ViewerPane, bg: ?bridge.PageBackground) void {
    const next: ?color_math.Rgb = if (bg) |c| pageCanvas(c) else null;
    if (std.meta.eql(self.page_bg, next)) return;
    self.page_bg = next;
    // The backdrop behind a composition-hosted page takes the new colour (T4152).
    if (self.comp_visual != null) self.placeCompPage();
    const h = self.hwnd orelse return;
    // The card is the parent's paint, outside this window.
    if (w32.GetParent(h)) |parent| _ = w32.InvalidateRect(parent, null, 0);
}

/// A reported page colour as the opaque colour the user sees: over white,
/// which is what WebView2 lays a website on.
fn pageCanvas(c: bridge.PageBackground) color_math.Rgb {
    const a = std.math.clamp(c.a, 0, 1);
    const over = struct {
        fn ch(v: u8, t: f64) u8 {
            return @intFromFloat(@round(@as(f64, @floatFromInt(v)) * t + 255.0 * (1 - t)));
        }
    };
    return .{ .r = over.ch(c.r, a), .g = over.ch(c.g, a), .b = over.ch(c.b, a) };
}

/// Replace the pane's heading list with its own copy of `items`.
///
/// All-or-nothing: the new list is built before the old one is freed, so an
/// allocation failure part-way leaves the pane showing the headings it already
/// had rather than half a document's worth.
fn setHeadings(self: *ViewerPane, alloc: Allocator, items: []const bridge.Heading) void {
    const owned = alloc.alloc(Heading, items.len) catch return;
    var filled: usize = 0;
    for (items, 0..) |item, i| {
        const id = alloc.dupe(u8, item.id) catch return freeOwned(alloc, owned, filled);
        const text = alloc.dupe(u8, item.text) catch {
            alloc.free(id);
            return freeOwned(alloc, owned, filled);
        };
        owned[i] = .{ .id = id, .text = text, .level = item.level };
        filled += 1;
    }
    self.clearHeadings(alloc);
    self.headings = owned;

    // The render that produced these headings also reset the page's own
    // padding, so the next layout pass must re-push the gutter even when its
    // width did not change.
    self.toc_gutter_css = -1;
    if (self.toc) |panel| panel.setItems(false);
    self.updateTOC(alloc);
}

fn freeOwned(alloc: Allocator, owned: []Heading, filled: usize) void {
    for (owned[0..filled]) |h| {
        alloc.free(h.id);
        alloc.free(h.text);
    }
    alloc.free(owned);
}

/// Drop the heading list AND the active id. They go together on purpose: the
/// active id names a heading in this list, so keeping it across a new document
/// would highlight a row that no longer exists. The page re-reports it
/// immediately anyway — `indexHeadings` posts `headings` then `active`.
fn clearHeadings(self: *ViewerPane, alloc: Allocator) void {
    for (self.headings) |h| {
        alloc.free(h.id);
        alloc.free(h.text);
    }
    if (self.headings.len > 0) alloc.free(self.headings);
    self.headings = &.{};
    if (self.active_heading) |id| alloc.free(id);
    self.active_heading = null;

    // The panel's rows BORROW the ids just freed: rebuild them (to empty) in
    // the same breath, and retract the card — a document with no headings has
    // no contents. No script push here: the page this padding belonged to is
    // being replaced or torn down.
    if (self.toc) |panel| {
        panel.setItems(false);
        panel.hide();
    }
    self.toc_mode = .hidden;
    self.toc_open = false;
    self.toc_gutter_css = 0;
    self.pushContentsButton(false);
}

fn setActiveHeading(self: *ViewerPane, alloc: Allocator, id: ?[]const u8) void {
    const dup: ?[]u8 = if (id) |v| (alloc.dupe(u8, v) catch return) else null;
    if (self.active_heading) |old| alloc.free(old);
    self.active_heading = dup;
    // The card's highlight follows the page's own reports — including the
    // pin a row click sets, which the page holds through its smooth scroll.
    if (self.toc) |panel| panel.syncActiveFromPane(true);
}

// -------------------------------------------------------------------------
// The table-of-contents card (T160)
// -------------------------------------------------------------------------

/// Recompute the card's presentation for the pane's current size and heading
/// list, place (or retract) the panel, and keep the page's gutter and the nav
/// bar's contents button in step. The one entry point — headings arriving,
/// bounds syncs, width drags and the overlay toggle all funnel here (Mac's
/// `updateSidePanelLayout`).
fn updateTOC(self: *ViewerPane, alloc: Allocator) void {
    const h = self.hwnd orelse return;
    var r: w32.RECT = undefined;
    if (w32.GetClientRect(h, &r) == 0) return;
    const width = @max(r.right - r.left, 0);
    const height = @max(r.bottom - r.top, 0);
    var top: i32 = 0;
    if (self.nav) |nav| {
        top = @min(
            nav_layout.Layout.init(self.scale, width, nav.shown()).bar_h,
            height,
        );
    }

    const pane_w_dip = @as(f32, @floatFromInt(width)) / self.scale;
    // What the card would be listing: a diff's files, else the document's
    // headings. The two-item floor is the same question for both — one file
    // is not a tree worth taking a strip of the pane for, the same way one
    // heading is not a table of contents.
    //
    // For a diff that is the number of files the DIFF has, not the number the
    // tree is currently showing: shutting folders until one file is left would
    // otherwise retract the card, and with it the only way to open them again.
    const items = if (self.diff_tree != null)
        (if (self.diff_probe) |*p| p.files.items.len else 0)
    else
        self.headings.len;
    const wanted = toc_layout.mode(pane_w_dip, items);

    if (wanted == .hidden) {
        self.logPanelLayout(.hidden, items);
        self.toc_mode = .hidden;
        self.toc_open = false;
        if (self.toc) |panel| panel.hide();
        self.pushContentsButton(false);
        self.pushGutter(alloc, 0);
        return;
    }

    if (self.toc_width_dip == 0) self.toc_width_dip = viewer_prefs.loadWidth(alloc);
    if (self.toc == null) {
        self.toc = ViewerTOCPanel.create(alloc, self, self.hinstance, h);
        const panel = self.toc orelse {
            log.warn("viewer TOC panel could not be created; document has no contents card", .{});
            return;
        };
        panel.setItems(false);
    }
    const panel = self.toc.?;

    // Entering the compact layout closes the overlay (it opens only from its
    // button) and hands the bar its contents toggle. The card's opener is
    // therefore always reachable, because the bar itself always is (T1185) -
    // which is what the compact layout used to need its own pin for.
    if (wanted == .compact and self.toc_mode != .compact) self.toc_open = false;
    self.logPanelLayout(wanted, items);
    self.toc_mode = wanted;
    self.pushContentsButton(wanted == .compact);

    const visible = wanted == .gutter or self.toc_open;
    const placement = panel.place(
        self.scale,
        top,
        width,
        @max(height - top, 0),
        self.toc_width_dip,
        visible,
    );

    // Only the gutter reserves page space; the compact overlay floats over
    // the document the way a menu does.
    const css: f32 = if (placement.which == .gutter)
        toc_layout.gutterCssWidth(placement.card_w_dip)
    else
        0;
    self.pushGutter(alloc, css);
}

/// Report a CHANGE in the side panel's presentation, once per change.
///
/// The acceptance oracle for the gutter/overlay switch (T160, T464). It has to
/// be the GUI's own stderr for the same reason the diff listing does: `+list`
/// cannot see a child window's contents and the suite runs on a background
/// desktop where nothing can photograph one. Only on a change, because
/// `updateTOC` runs on every bounds sync and a line per sync would be noise
/// that hid the transition it exists to show.
fn logPanelLayout(self: *ViewerPane, wanted: toc_layout.Mode, items: usize) void {
    if (wanted == self.toc_mode) return;
    log.info("viewer panel pane={s} layout={s} kind={s} items={d}", .{
        self.paneId(),
        @tagName(wanted),
        if (self.diff_tree != null) "files" else "contents",
        items,
    });
}

/// Hand the page how much left padding to reserve for the card (CSS px; the
/// page's device-pixel ratio makes CSS px == DIP). The card floats OVER the
/// web view rather than beside it — insetting the web view natively left a
/// seam of window background where the page's own background should be
/// (Mac's `pushSidePanelGutter`, and viewer.js's `setGutter` comment).
fn pushGutter(self: *ViewerPane, alloc: Allocator, css: f32) void {
    if (css == self.toc_gutter_css) return;
    if (!self.page_loaded) return;
    self.toc_gutter_css = css;
    var buf: [64]u8 = undefined;
    const js = std.fmt.bufPrint(&buf, "window.__viewer.setGutter({d})", .{css}) catch return;
    self.executeScript(alloc, js);
}

/// The nav bar's contents button (compact layout only): slide the card in or
/// out. The open state is ephemeral by design.
pub fn toggleTOCPanel(self: *ViewerPane) void {
    const p = self.pending orelse return;
    if (self.toc_mode != .compact) return;
    self.toc_open = !self.toc_open;
    self.updateTOC(p.alloc);
}

/// A card row was clicked: scroll the page to that heading. The page's
/// `scrollToAnchor` PINS the scroll spy to the clicked heading for the length
/// of the smooth scroll — the highlight must not walk off the row the user
/// asked for — and posts the pinned id back as an `active` message, which is
/// what moves this side's selection. The user's next scroll gesture hands the
/// spy back (all of that lives in viewer.js; this side must not fight it).
pub fn tocRowClicked(self: *ViewerPane, id: []const u8) void {
    const p = self.pending orelse return;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(p.alloc);
    out.appendSlice(p.alloc, "window.__viewer.scrollToAnchor(") catch return;
    content.appendJsString(p.alloc, &out, id) catch return;
    out.append(p.alloc, ')') catch return;
    self.executeScript(p.alloc, out.items);

    // The overlay is a menu in the narrow layout: using it dismisses it.
    if (self.toc_mode == .compact and self.toc_open) {
        self.toc_open = false;
        self.updateTOC(p.alloc);
    }
}

// -------------------------------------------------------------------------
// The changed-files card (T464)
// -------------------------------------------------------------------------

/// The file tree the side panel should list, or null when this pane is not
/// showing a diff. The card reads this to decide WHAT it is a card of.
pub fn diffTree(self: *const ViewerPane) ?*const file_tree.Tree {
    if (self.diff_tree) |*t| return t;
    return null;
}

fn clearDiffTree(self: *ViewerPane, alloc: Allocator) void {
    if (self.diff_tree) |*t| t.deinit();
    self.diff_tree = null;
    for (self.diff_collapsed.items) |k| alloc.free(k);
    self.diff_collapsed.clearRetainingCapacity();
    // Leaving the diff takes the filter with it (Mac's `clearDiffState`): the
    // next diff this pane shows must not open pre-narrowed by a query typed
    // against a different one.
    self.diff_filter.clearRetainingCapacity();
}

/// Rebuild the file tree from the probe's current listing and hand it to the
/// card. Called from the same place the page's listing is pushed, so what the
/// panel lists and what the page renders can never describe different diffs.
///
/// The collapsed set is deliberately NOT cleared here: a poll that adds a file
/// must not re-open every folder the reader shut.
fn rebuildDiffTree(self: *ViewerPane, alloc: Allocator, keep_scroll: bool) void {
    const probe = if (self.diff_probe) |*p| p else return;
    if (self.diff_tree) |*t| t.deinit();
    self.diff_tree = null;

    // A transient view of the probe's entries: `file_tree.build` copies
    // everything it keeps, so nothing outlives this call.
    const views = alloc.alloc(viewer_diff.File, probe.files.items.len) catch return;
    defer alloc.free(views);
    for (probe.files.items, 0..) |*e, i| views[i] = e.view();

    const keys = alloc.alloc([]const u8, self.diff_collapsed.items.len) catch return;
    defer alloc.free(keys);
    for (self.diff_collapsed.items, 0..) |k, i| keys[i] = k;

    self.diff_tree = file_tree.buildFiltered(alloc, views, keys, self.diff_filter.items) catch null;
    if (self.toc) |panel| panel.setItems(keep_scroll);
    self.updateTOC(alloc);

    // The acceptance oracle for the card, and it has to be the GUI's own
    // stderr for the same reason the listing line does (T463): `+list` cannot
    // see a child window's contents and the suite runs on a background desktop
    // where nothing can photograph one. This is the ONE line that says what
    // the panel is showing.
    var rows: usize = 0;
    var folders: usize = 0;
    var sections: usize = 0;
    var files_shown: usize = 0;
    var filtered = false;
    if (self.diff_tree) |*t| {
        filtered = t.filtered;
        rows = t.rows.len;
        for (t.rows) |r| switch (r.kind) {
            .folder => folders += 1,
            .section => sections += 1,
            .file => files_shown += 1,
        };
    }
    log.info(
        "viewer tree pane={s} rows={d} files={d} folders={d} sections={d} shut={d} layout={s} selected={s} filtered={d} total={d}",
        .{
            self.paneId(),
            rows,
            files_shown,
            folders,
            sections,
            self.diff_collapsed.items.len,
            @tagName(self.toc_mode),
            self.diff_file orelse "-",
            @intFromBool(filtered),
            probe.files.items.len,
        },
    );
}

/// The card's filter text, borrowed. Empty when nothing is typed.
pub fn diffFilter(self: *const ViewerPane) []const u8 {
    return self.diff_filter.items;
}

/// The filter field's text moved (T1336): narrow the tree. Every keystroke is
/// applied straight away — the tree is rebuilt from a listing already in
/// memory, so a keystroke costs a pass over the paths and nothing else (Mac's
/// `setDiffFilter` makes the same call).
///
/// The list starts again from the top: the rows under the pointer have all
/// changed, so holding the old scroll offset would hold nothing in particular.
pub fn setDiffFilter(self: *ViewerPane, text: []const u8) void {
    const p = self.pending orelse return;
    if (std.mem.eql(u8, self.diff_filter.items, text)) return;
    self.diff_filter.clearRetainingCapacity();
    self.diff_filter.appendSlice(p.alloc, text) catch {
        self.diff_filter.clearRetainingCapacity();
    };
    // Its own line, ahead of the tree line it causes, because the text can
    // hold spaces and the tree line's fields are space-separated. The filter
    // is LAST so a reader can take the rest of the line as the query.
    log.info("viewer tree pane={s} filter={s}", .{ self.paneId(), self.diff_filter.items });
    if (self.diff_tree == null) return;
    self.rebuildDiffTree(p.alloc, false);
}

/// Return in the filter field: open the hit at the top of the list — the
/// "type a few letters and go" path that makes this a jump-to-file field
/// rather than only a way to shorten the list (Mac's `openFirstFilteredFile`).
/// Nothing matching is nothing to open.
pub fn diffFilterSubmitted(self: *ViewerPane) void {
    const tree = if (self.diff_tree) |*t| t else return;
    const index = file_tree.firstFile(tree.rows) orelse {
        log.info("viewer tree pane={s} submit=-", .{self.paneId()});
        return;
    };
    const probe = if (self.diff_probe) |*probe| probe else return;
    if (index >= probe.files.items.len) return;
    // The PROBE's copy of the path, not the tree row's: opening a file can
    // rebuild the card, and the row would go with it mid-call.
    const path = probe.files.items[index].path;
    log.info("viewer tree pane={s} submit={s}", .{ self.paneId(), path });
    self.diffFileClicked(path);
}

/// Escape in the filter field: put the whole list back and hand the caret to
/// the diff — the same "throw the edit away" contract the address field has
/// (Mac's `.clearDiffFilter`).
pub fn diffFilterEscaped(self: *ViewerPane) void {
    if (self.toc) |panel| panel.clearFilterField();
    self.setDiffFilter("");
    if (self.controller) |c| _ = c.moveFocus(.programmatic);
}

/// Whether the card's filter field holds the caret — the input to
/// `viewer_find.Focus.diff_filter`.
fn diffFilterFocused(self: *const ViewerPane) bool {
    const panel = self.toc orelse return false;
    return panel.filterFocused();
}

/// Leaving diff mode: the card goes back to listing headings.
fn dropDiffTree(self: *ViewerPane, alloc: Allocator) void {
    if (self.diff_tree == null) return;
    self.clearDiffTree(alloc);
    if (self.toc) |panel| panel.setItems(false);
    self.updateTOC(alloc);
}

/// A file row was clicked: open that file's patch. There is no scroll spy to
/// pin — the page shows one file at a time — so the selection moves as soon as
/// the pane knows which file it is, rather than waiting for the patch.
pub fn diffFileClicked(self: *ViewerPane, path: []const u8) void {
    const p = self.pending orelse return;
    const probe = if (self.diff_probe) |*probe| probe else return;
    for (probe.files.items, 0..) |f, i| {
        if (!std.mem.eql(u8, f.path, path)) continue;
        self.openDiffFile(p.alloc, i, null);
        if (self.toc) |panel| panel.syncActiveFromPane(true);
        // The overlay is a menu in the narrow layout: using it dismisses it.
        if (self.toc_mode == .compact and self.toc_open) {
            self.toc_open = false;
            self.updateTOC(p.alloc);
        }
        return;
    }
}

/// A folder row was clicked: open it or shut it. The list stays where it is —
/// the row you clicked must not slide out from under the pointer.
pub fn diffFolderClicked(self: *ViewerPane, key: []const u8) void {
    const p = self.pending orelse return;
    var found: ?usize = null;
    for (self.diff_collapsed.items, 0..) |k, i| {
        if (std.mem.eql(u8, k, key)) {
            found = i;
            break;
        }
    }
    if (found) |i| {
        p.alloc.free(self.diff_collapsed.orderedRemove(i));
    } else {
        const owned = p.alloc.dupe(u8, key) catch return;
        self.diff_collapsed.append(p.alloc, owned) catch {
            p.alloc.free(owned);
            return;
        };
    }
    log.info("viewer tree pane={s} folder={s}", .{ self.paneId(), key });
    self.rebuildDiffTree(p.alloc, true);
}

/// A resize drag is moving the card's right edge (called continuously with
/// the absolute width the drag implies, so the card cannot drift from
/// accumulated deltas). The card, the handle, and the page's gutter all
/// derive from this — one layout pass moves all three together.
pub fn setTOCWidthLive(self: *ViewerPane, proposed_dip: f32) void {
    const p = self.pending orelse return;
    const h = self.hwnd orelse return;
    var r: w32.RECT = undefined;
    if (w32.GetClientRect(h, &r) == 0) return;
    const pane_w_dip = @as(f32, @floatFromInt(r.right - r.left)) / self.scale;
    const clamped = toc_layout.clampWidth(proposed_dip, pane_w_dip);
    if (clamped == self.toc_width_dip) return;
    self.toc_width_dip = clamped;
    self.updateTOC(p.alloc);
}

/// The resize drag ended: the chosen width is worth persisting. Saved once on
/// mouse-up rather than per pixel of drag (Mac's `onDragEnded`).
pub fn commitTOCWidth(self: *ViewerPane) void {
    const p = self.pending orelse return;
    if (self.toc_width_dip > 0) viewer_prefs.saveWidth(p.alloc, self.toc_width_dip);
}

/// Install the P2 blob and subscribe to what it posts back.
///
/// Non-fatal in both halves, and for the same reason `subscribeNewWindowRequested`
/// is: a pane that cannot inject still shows its page, it just has no selection
/// toolbar. Called from `adoptController` BEFORE the first navigation — a script
/// added after a page has started loading does not reach that page.
fn subscribeBridge(self: *ViewerPane) void {
    std.debug.assert(self.web_message_handler == null);
    const c = self.controller orelse return;
    const p = self.pending orelse return;
    const alloc = p.alloc;
    const web = c.coreWebView() orelse return;
    defer web.release();

    // The blob is ~12 KB of ASCII and the API wants UTF-16. Converted here
    // rather than at comptime so the pure module stays free of a 12 k-iteration
    // comptime loop; it runs once per pane and the buffer is transient because
    // `AddScriptToExecuteOnDocumentCreated` copies the string.
    if (std.unicode.utf8ToUtf16LeAllocZ(alloc, bridge.injected_js)) |wide| {
        defer alloc.free(wide);
        if (AddScriptCompletedHandler.create(alloc, p)) |handler| {
            p.refs += 1;
            defer handler.release(); // takes the borrowed token reference if it was the last
            if (!web.addScriptToExecuteOnDocumentCreated(wide.ptr, @ptrCast(handler))) {
                log.warn("AddScriptToExecuteOnDocumentCreated was refused; no quoting in this pane", .{});
            }
        } else |_| {}
    } else |_| {
        log.warn("could not widen the viewer bridge script; no quoting in this pane", .{});
    }

    // The iframes' half of the link menu (T928), independent of the page's own
    // subscription below: either can fail without costing the other.
    self.subscribeFrames(web);

    const handler = WebMessageReceivedHandler.create(alloc, p) catch return;
    // The token reference the handler borrows. Taken BEFORE the object can
    // reach a runtime that might release it.
    p.refs += 1;
    if (!web.addWebMessageReceived(@ptrCast(handler))) {
        log.warn("add_WebMessageReceived failed; the page cannot talk back", .{});
        handler.release(); // takes the borrowed token reference with it
        return;
    }
    self.web_message_handler = handler;
}

// -------------------------------------------------------------------------
// File mode (T90e, design §5/§6)
//
// A file-mode pane loads the BUNDLED TEMPLATE from a synthetic origin and gets
// its content injected afterwards. Two subscriptions make that work:
//
//   * `WebResourceRequested` serves every request the template makes —
//     `viewer.html` itself, its stylesheets, its vendored scripts, and any
//     image the rendered markdown references — out of the three tiers
//     `viewer_content.zig` computes. Nothing reaches the network; the origin
//     does not exist in DNS.
//   * `NavigationCompleted` is when `window.__viewer` exists, so it is when
//     the file's bytes can be handed over.
// -------------------------------------------------------------------------

/// `ICoreWebView2WebResourceRequestedEventHandler`.
const WebResourceRequestedHandler = com.CallbackOwning(
    iface.IID_WebResourceRequestedHandler,
    onWebResourceRequested,
    releasePendingToken,
);

/// `ICoreWebView2NavigationCompletedEventHandler`.
const NavigationCompletedHandler = com.CallbackOwning(
    iface.IID_NavigationCompletedHandler,
    onNavigationCompleted,
    releasePendingToken,
);

/// `ICoreWebView2ExecuteScriptCompletedHandler`. Nothing to do on success; the
/// slot exists so a failure to inject is a log line rather than a blank pane
/// with no explanation.
const ExecuteScriptCompletedHandler = com.CallbackOwning(
    iface.IID_ExecuteScriptCompletedHandler,
    onExecuteScriptCompleted,
    releasePendingToken,
);

fn onExecuteScriptCompleted(p: *Pending, result: com.HRESULT, value: ?[*:0]const u16) com.HRESULT {
    _ = p;
    _ = value;
    if (com.failed(result)) log.warn(
        "ExecuteScript failed hr=0x{X:0>8}; the pane will show an empty document",
        .{@as(u32, @bitCast(result))},
    );
    return com.S_OK;
}

/// Register the resource interception and the navigation hook on a freshly
/// adopted controller.
///
/// Both are registered for EVERY pane, web mode included, rather than only for
/// file panes: a pane navigates between the two over its life, and a
/// subscription that has to be added later would have to be added from inside
/// a navigation. The filter matches only our synthetic origin, so a pane
/// showing a website never sees a resource event.
fn subscribeFileMode(self: *ViewerPane) void {
    std.debug.assert(self.resource_handler == null);
    std.debug.assert(self.navigation_handler == null);
    const c = self.controller orelse return;
    const p = self.pending orelse return;
    const web = c.coreWebView() orelse return;
    defer web.release();

    resources: {
        const handler = WebResourceRequestedHandler.create(p.alloc, p) catch break :resources;
        p.refs += 1;
        // The filter FIRST: with no filter registered the event never fires,
        // and a handler added to an unfiltered view is a silent no-op rather
        // than an error.
        const filter = std.unicode.utf8ToUtf16LeStringLiteral(content.resource_filter);
        if (!web.addWebResourceRequestedFilter(filter, .all)) {
            log.warn("AddWebResourceRequestedFilter failed; file viewers cannot load", .{});
            handler.release();
            break :resources;
        }
        // The PAGE host (T601), registered alongside rather than instead: the
        // two origins are served from different roots, and a pane crosses
        // between them over its life (a markdown doc linking to an html file,
        // and Back out of it again).
        //
        // A failure here is NOT fatal to the subscription, unlike the one
        // above: it costs rendered `.html` panes and nothing else, and taking
        // markdown down with it would trade one mode for two.
        const page_filter = std.unicode.utf8ToUtf16LeStringLiteral(content.page_resource_filter);
        if (!web.addWebResourceRequestedFilter(page_filter, .all)) {
            log.warn("AddWebResourceRequestedFilter failed; .html files cannot render", .{});
        }
        if (!web.addWebResourceRequested(@ptrCast(handler))) {
            log.warn("add_WebResourceRequested failed; file viewers cannot load", .{});
            handler.release();
            break :resources;
        }
        self.resource_handler = handler;
    }

    const handler = NavigationCompletedHandler.create(p.alloc, p) catch return;
    p.refs += 1;
    if (!web.addNavigationCompleted(@ptrCast(handler))) {
        log.warn("add_NavigationCompleted failed; file content cannot be injected", .{});
        handler.release();
        return;
    }
    self.navigation_handler = handler;
}

fn onNavigationCompleted(
    p: *Pending,
    sender: ?*iface.ICoreWebView2,
    args: ?*iface.ICoreWebView2NavigationCompletedEventArgs,
) com.HRESULT {
    _ = sender;
    const self = p.pane orelse return com.S_OK;
    self.wait_progress +%= 1;
    // The document that just replaced the old one took the old one's iframes
    // with it; drop our references now rather than at the next iframe or at
    // close (T3055). Before the success check: a failed load replaced the
    // old document too.
    self.pruneFrames();
    // A failed load has no `window.__viewer` to call, and injecting into
    // Chromium's own error page would throw in someone else's document. It is
    // also not a page `+reload` may re-render into, which is why the flag is
    // set AFTER this check and for both modes (T390).
    if (args) |a| if (!a.isSuccess()) {
        log.warn(
            "viewer navigation did not complete (status={?d}); no content injected",
            .{a.webErrorStatus()},
        );
        return com.S_OK;
    };
    self.page_loaded = true;
    // Loaded by whatever road: a reload a dead renderer left owed is paid
    // (T3146).
    self.process_reload_gate.loaded();
    // ...and a page that was hung is not any more (T3147).
    self.hang_watch.answered();
    // A new page: the hero tile's next capture goes out on the ordinary
    // cadence, whatever the old page settled to (T3050).
    self.snap_unchanged = false;
    // A re-hosted page (T4099) goes back to its scroll offset - last, so a
    // template's content script below runs first and the page has its height.
    defer self.restoreRehostScroll();
    // Keyboard page zoom survives navigation (T161): re-push a non-default
    // factor so following a link or reloading keeps the chosen zoom — the
    // same re-apply Mac does after `didFinish`.
    if (self.zoom_factor != 1.0) self.pushZoom();
    // So does an open search (T1184). The find script is re-injected into the
    // new document with NO state, so a card left open would be showing a count
    // for a page that is gone. Before the mode-specific returns below: a
    // website navigation needs this most, since it is the one that changes the
    // document out from under a search — and ahead of the content injection
    // too, since the page's own mutation observer picks the rendered content up
    // 200ms later anyway.
    self.refreshFindAfterLoad();
    // A rendered `.html` file has nothing to inject either — the web view
    // loaded the page, and the page is the content (T601). The one exception is
    // the fallback, where the template is on screen precisely so the pane can
    // say which file it could not read.
    if (self.mode == .html) {
        if (self.html_fallback) self.injectError(
            p.alloc,
            content.error_unreadable,
            self.file_path orelse self.location orelse "",
        );
        return com.S_OK;
    }
    // Web mode has nothing to inject — the page IS the content.
    if (!self.mode.usesTemplate()) return com.S_OK;
    self.pushGlassToPage();
    // A navigation is a fresh picture: it opens at best-fit (T3532).
    self.image_previous = null;
    self.renderFileContent();
    return com.S_OK;
}


/// Test seam (the live host-floor test only): when set, every routed link is
/// RECORDED here as `<kind>:<target>` instead of reaching `ShellExecuteW` or
/// the split tree. The test must observe routing without opening the user's
/// real browser over a green lane — and a bare test pane has no split tree to
/// open a viewer into anyway.
pub const LinkSink = struct {
    alloc: Allocator,
    entries: std.ArrayList([]u8) = .empty,

    pub fn append(self: *LinkSink, kind: []const u8, target: []const u8) void {
        const s = std.fmt.allocPrint(self.alloc, "{s}:{s}", .{ kind, target }) catch return;
        self.entries.append(self.alloc, s) catch self.alloc.free(s);
    }

    pub fn deinit(self: *LinkSink) void {
        for (self.entries.items) |e| self.alloc.free(e);
        self.entries.deinit(self.alloc);
    }
};
pub var link_sink: ?*LinkSink = null;

/// Reload this pane's content in place: the `+reload` verb, and (T391) the
/// file watcher's re-render. Mac's `ViewerView.reloadContent`, whose three-way
/// branch lives in `viewer_content.reloadPlan` so it is checkable without a
/// browser.
///
/// Safe to call in any state — a pane with no controller has no completed load
/// either, so it takes the `full_load` branch, and `applyNavigation` is already
/// a no-op until there is something to navigate.
pub fn reloadContent(self: *ViewerPane, reason: content.ReloadReason) void {
    // New content is coming: the hero tile stops waiting out a settled
    // interval for the old picture (T3050).
    self.snap_unchanged = false;
    // An html pane sitting on the fallback template has no page to reload: the
    // file it wants is the one that was missing, so the recovery is to try the
    // navigation again — which is exactly what a save of that file should do.
    if (self.mode == .html and self.html_fallback) {
        if (self.pending) |p| self.syncHtmlGrant(p.alloc);
        self.applyNavigation();
        return;
    }
    // An explicit reload re-reads the file as it stands: that is what is on
    // screen next, so a later save is judged against it (T3037).
    if (reason == .chrome) self.file_reload_gate.note(self.fileStamp());
    switch (content.reloadPlan(self.mode, self.page_loaded, reason)) {
        .full_load => self.applyNavigation(),
        .rerender => {
            // The same picture again: remember its size and zoom, so a
            // same-size answer keeps both (T3532). A full load is a
            // navigation and clears this on the way in. A second save landing
            // before the first one decoded has measured nothing new, so the
            // picture the first one remembered is still the one to keep.
            if (self.mode == .image) self.image_previous = viewer_image.Previous.of(
                self.image_geometry,
                self.image_zoom,
                self.image_fitting,
            ) orelse self.image_previous;
            self.renderFileContent();
        },
        .refetch => self.refetchFromOrigin(),
        .reload_in_place => self.reloadInPlace(),
    }
}

/// A plain reload: the page is re-fetched, its history entry is replaced rather
/// than pushed, and the engine restores the scroll offset across it.
///
/// This is what a SAVE does to a rendered `.html` file (T601) — Mac's `reload()`
/// against its `reloadFromOrigin()`. Editing a long page must not throw the
/// reader back to the top of it, and page-host responses carry
/// `Cache-Control: no-store`, so "plain" still means the bytes now on disk.
fn reloadInPlace(self: *ViewerPane) void {
    const c = self.controller orelse return;
    const web = c.coreWebView() orelse return;
    defer web.release();
    self.wakeForWork(web);
    if (!web.reload()) log.warn("Reload failed for this pane", .{});
}

/// Re-fetch the current web page from its ORIGIN, bypassing caches.
///
/// `Reload()` is a normal reload and may serve the cache, which is the answer
/// the user ran `+reload` to get rid of; DevTools' `Page.reload` with
/// `ignoreCache` is the only way to say it through this API. The plain reload
/// stays as the fallback because a refused DevTools call must still reload the
/// page rather than do nothing (design P8).
fn refetchFromOrigin(self: *ViewerPane) void {
    const c = self.controller orelse return;
    const web = c.coreWebView() orelse return;
    defer web.release();
    self.wakeForWork(web);

    const method = std.unicode.utf8ToUtf16LeStringLiteral(content.devtools_reload_method);
    const params = std.unicode.utf8ToUtf16LeStringLiteral(content.devtools_reload_params);
    if (web.callDevToolsProtocolMethod(method, params, null)) return;

    log.warn("Page.reload was refused; falling back to a cache-allowed reload", .{});
    if (!web.reload()) log.warn("Reload failed for this pane", .{});
}

/// Read the viewed file and hand it to the page. Every failure below ends in
/// the page's own error card rather than a blank pane: a viewer that shows
/// nothing and says nothing is indistinguishable from one that is still
/// loading.
fn renderFileContent(self: *ViewerPane) void {
    const p = self.pending orelse return;
    const alloc = p.alloc;
    // A diff has no file to read: its content comes from git, asynchronously,
    // and arrives on `WM_APP_VIEWER_DIFF` (T463). The page is ready NOW, which
    // is what this call means, so this is where the first listing is asked for
    // — and why `diff_pushed` is cleared by every navigation: a freshly-loaded
    // page must be handed the listing even when git's answer has not moved.
    if (self.mode == .diff) {
        self.diff_pushed = false;
        self.refreshDiff();
        return;
    }
    const path = self.file_path orelse {
        self.injectError(alloc, content.error_unreadable, self.location orelse "");
        return;
    };

    // A picture is handed over as a URL, not as bytes (T1183): the pane
    // already serves the viewed file's own directory to the page, so the
    // decode belongs to the image decoder the web view ships rather than to a
    // base64 copy of the file inside a script. Whether it decoded comes back
    // as an `image` message, which is also where the fit is computed.
    if (self.mode == .image) {
        self.startImage(alloc, path);
        return;
    }

    // Neither has content to inject: a website is its own page, and so is a
    // rendered `.html` file (T601) - the web view loaded it directly. A diff
    // and an image both answered above, before there was any text to read.
    switch (self.mode) {
        .markdown, .code => {},
        .web, .html, .diff, .image => return,
    }

    // The read, the UTF-8 check and the escape run on a worker (T3224): up to
    // 32 MB of it on the GUI thread froze every terminal in the window, and on
    // a slow or network path for as long as the read took. The newest request
    // wins; the completion lands on `WM_APP_VIEWER_DOCUMENT`.
    self.document_generation +%= 1;
    if (self.document_read) |*reader| {
        if (reader.request(path, self.mode, self.document_generation)) return;
    }
    // No host window yet (or no memory or thread for a job): read inline, as
    // every render did before.
    if (self.document_read) |*reader| reader.slow.pause();
    var bytes: usize = 0;
    const outcome = viewer_document.read(alloc, self.mode, path, &bytes);
    defer outcome.deinit(alloc);
    self.applyDocument(alloc, path, outcome, bytes, null, self.document_generation);
}

/// Hand a finished document read to the page: the script, or the error card.
/// `read_ms` is the worker's time, null for an inline read.
fn applyDocument(
    self: *ViewerPane,
    alloc: Allocator,
    path: []const u8,
    outcome: viewer_document.Outcome,
    bytes: usize,
    read_ms: ?u64,
    generation: u64,
) void {
    self.document_shown = generation;
    switch (outcome) {
        .none => {},
        .failure => |title| self.injectError(alloc, title, path),
        .script => |js| {
            // One line per read, with its size: the T3037 acceptance counts
            // renders by it and checks the catch-up read the LATEST bytes.
            log.debug("viewer pane {s}: file rendered bytes={d} read_ms={d}", .{
                self.paneId(), bytes, read_ms orelse 0,
            });
            self.executeScriptWide(alloc, js);
        },
    }
}

/// Whether the newest render asked for has reached the page (T3224). The
/// document is read on a worker, so `page_loaded` alone no longer means the
/// content is there: a script queued before this is true runs against an
/// empty template.
/// True for a mode with no document to read (a website, an html page, a diff,
/// an image): nothing is owed.
pub fn documentRendered(self: *const ViewerPane) bool {
    switch (self.mode) {
        .markdown, .code => {},
        .web, .html, .diff, .image => return true,
    }
    return self.document_shown == self.document_generation;
}

/// The document worker's completion (T3224). Applied only when it is still the
/// newest render asked for, of the document the pane is still showing.
fn completeDocument(self: *ViewerPane) void {
    const reader = if (self.document_read) |*r| r else return;
    const job = reader.complete() orelse return;
    defer job.finish();
    const p = self.pending orelse return;
    const current = self.file_path orelse return;
    if (job.generation != self.document_generation or
        job.mode != self.mode or
        !std.mem.eql(u8, job.path, current))
    {
        log.debug("viewer pane {s}: document read superseded (gen {d} < {d})", .{
            self.paneId(), job.generation, self.document_generation,
        });
        return;
    }
    self.applyDocument(p.alloc, job.path, job.outcome, job.bytes, job.read_ms, job.generation);
}

// -------------------------------------------------------------------------
// Image mode (T1183)
//
// The picture is drawn by the page and the ZOOM is decided here. The page
// reports what it measured and what the user did; `viewer_image.Geometry` —
// pure, and asserted in the none lane — answers with a scale, which goes back
// down as `setImageTransform`. Nothing about fit, 100% or the double-click
// toggle is decided on the page side.
// -------------------------------------------------------------------------

/// Point the page at `path` and start from a clean zoom. The fit cannot be
/// computed yet: nobody has measured the picture, and that answer arrives as
/// the page's `loaded` message.
fn startImage(self: *ViewerPane, alloc: Allocator, path: []const u8) void {
    self.image_route = viewer_image.route(content.extension(path));
    self.loadImage(alloc, path);
}

/// Hand the page a fresh revision of the picture under the current route.
/// Also the WIC retry's re-load, which keeps the route it was just given.
fn loadImage(self: *ViewerPane, alloc: Allocator, path: []const u8) void {
    self.image_revision +%= 1;
    self.image_zoom = 1;
    self.image_fitting = true;
    self.image_geometry = .{};
    self.image_failure = null;
    log.info("viewer image load pane={s} rev={d} route={s} keep={}", .{
        self.paneId(), self.image_revision, @tagName(self.image_route), viewer_image.Previous.keepsScroll(self.image_previous),
    });

    // A large picture is staged on the worker and the page pointed at it when
    // it is ready (T3241): `showStaged`. Everything else is asked for now.
    if (self.stageImage(path)) return;
    const url = content.imageUrl(alloc, self.image_revision) catch return;
    defer alloc.free(url);
    self.showImageUrl(alloc, url, path);
}

/// `setImage(url)` for the picture at `path`.
fn showImageUrl(self: *ViewerPane, alloc: Allocator, url: []const u8, path: []const u8) void {
    // The page is told whether this is vector art: it is served from a
    // sentinel url with no extension, so the file's own name never reaches it.
    const vector = std.ascii.eqlIgnoreCase(content.extension(path), "svg");
    // A reload that may keep the zoom asks the page to hold its scroll too
    // (T3532); the page drops it again if the answer turns out to be a fit.
    const keep = viewer_image.Previous.keepsScroll(self.image_previous);
    const js = content.setImageCall(alloc, url, std.fs.path.basename(path), vector, keep) catch return;
    defer alloc.free(js);
    self.executeScript(alloc, js);
}

/// Start staging `path` into the scratch folder, if it is a picture worth
/// staging (`viewer_image.stage`) and this pane can (T3241). False leaves the
/// caller to serve it through the request, as every picture was before.
fn stageImage(self: *ViewerPane, path: []const u8) bool {
    const dir = (self.image_scratch orelse return false).dir;
    const decoder = if (self.image_decode) |*d| d else return false;
    const ext = content.extension(path);
    // Only the browser route's decision depends on the size. The document
    // cap (`max_file_bytes`) bounds copies made in this process, which a
    // staged picture never is, so it has its own; past it, the request path
    // answers as it always did.
    const size: u64 = if (self.image_route == .browser)
        (std.fs.cwd().statFile(path) catch return false).size
    else
        0;
    if (size > content.max_staged_bytes) return false;
    const how = viewer_image.stage(self.image_route, ext, size, content.stage_min_bytes) orelse return false;
    self.image_stage_seq += 1;
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const spill = std.fmt.bufPrint(&buf, "{s}\\{d}.{s}", .{ dir, self.image_stage_seq, how.extension(ext) }) catch return false;
    return decoder.stageJob(path, self.image_revision, how, spill);
}

/// A staged picture is ready (T3241): point the page at it on the scratch
/// host, and drop the one it replaces. A stage that failed falls back to the
/// request, which is how the failure card and the codec name are reached; a
/// stage the page has moved past is deleted unseen.
fn showStaged(self: *ViewerPane, alloc: Allocator, job: *ViewerImageDecode.Job) void {
    const spill = job.spill orelse return;
    const how = job.stage orelse return;
    const path = self.file_path orelse "";
    const current = self.mode == .image and job.revision == self.image_revision and
        std.mem.eql(u8, path, job.path);
    if (!current) {
        if (job.spilled) std.fs.cwd().deleteFile(spill) catch {};
        return;
    }
    if (!job.spilled) {
        log.info("viewer image stage failed pane={s} rev={d} route={s}; serving through the request", .{ self.paneId(), job.revision, @tagName(self.image_route) });
        const url = content.imageUrl(alloc, self.image_revision) catch return;
        defer alloc.free(url);
        self.showImageUrl(alloc, url, path);
        return;
    }
    const url = content.mappedImageUrl(alloc, std.fs.path.basename(spill), job.revision) catch return;
    defer alloc.free(url);
    self.showImageUrl(alloc, url, path);
    // The acceptance oracle's `served` line, the same shape as a request's:
    // the bytes the page will load, under the MIME the browser takes from the
    // staged file's extension. `parked=staged`: decoded or copied on the
    // worker, with no request parked at all.
    const mime = switch (how) {
        .decode => "image/bmp",
        .copy => content.mimeType(content.extension(spill)),
    };
    log.info(
        "viewer image served pane={s} rev={d} bytes={d} mime={s} route={s} decode_ms={d} parked=staged via=mapped",
        .{ self.paneId(), job.revision, job.len, mime, @tagName(self.image_route), job.decode_ms },
    );
    if (self.image_staged) |old| {
        if (!std.mem.eql(u8, old, spill)) std.fs.cwd().deleteFile(old) catch {};
        alloc.free(old);
    }
    self.image_staged = alloc.dupe(u8, spill) catch null;
}

/// Map this pane's scratch folder to `content.image_scratch_host` (T3241).
/// Must run BEFORE the page navigates: a mapping set while a document is up
/// never reaches that document, and re-pointing one later still serves the
/// old folder (both measured over the DevTools protocol). Called again for a
/// re-created controller, which needs its own mapping of the same folder.
///
/// The first folder this process claims also sweeps the ones a killed or
/// crashed Ghoztty left behind (`viewer_scratch.sweep`) - each can hold tens of
/// megabytes of staged picture, and nothing else would ever remove them.
fn mapImageScratch(self: *ViewerPane, alloc: Allocator) void {
    if (self.image_scratch == null) {
        const parent = viewer_scratch.defaultParent(alloc) orelse return;
        defer alloc.free(parent);
        self.image_scratch = viewer_scratch.claim(alloc, parent, self.paneId()) orelse return;
        if (!scratch_swept.swap(true, .monotonic)) _ = viewer_scratch.sweep(alloc, parent, self.paneId());
    }
    const dir = self.image_scratch.?.dir;
    const ok = mapped: {
        const c = self.controller orelse break :mapped false;
        const web = c.coreWebView() orelse break :mapped false;
        defer web.release();
        const v3 = web.queryV3() orelse break :mapped false;
        defer v3.release();
        const dir_w = std.unicode.wtf8ToWtf16LeAllocZ(alloc, dir) catch break :mapped false;
        defer alloc.free(dir_w);
        // `deny_cors`: the page may embed the folder's pictures, and no other
        // origin may read them.
        break :mapped v3.mapHostToFolder(std.unicode.utf8ToUtf16LeStringLiteral(content.image_scratch_host), dir_w, .deny_cors);
    };
    if (!ok) {
        log.warn("viewer image scratch folder cannot be mapped; large pictures go through the request", .{});
        self.image_scratch.?.release(alloc);
        self.image_scratch = null;
    }
}

/// Whether this process has swept abandoned scratch folders yet (T3241).
var scratch_swept: std.atomic.Value(bool) = .init(false);

/// Act on one `image` message from the page.
fn applyImageMessage(self: *ViewerPane, alloc: Allocator, msg: bridge.Image) void {
    // A message from a pane that is not showing a picture is a page talking
    // through a bridge that is open to any page. Nothing to answer.
    if (self.mode != .image) return;

    if (msg.event == .failed) {
        // One second chance (T1234): a raster the browser could not draw is
        // retried through WIC, so the picture shows whenever this machine can
        // show it anywhere.
        if (self.file_path) |path| {
            if (viewer_image.fallback(self.image_route, content.extension(path))) |next| {
                log.info("viewer image retry pane={s} route={s}", .{ self.paneId(), @tagName(next) });
                self.image_route = next;
                self.loadImage(alloc, path);
                return;
            }
        }
        // Same card every other file mode falls through to, rather than the
        // blank matte an undecodable file would otherwise leave — titled with
        // the codec to install when that is what is missing.
        self.image_previous = null;
        self.injectError(
            alloc,
            self.image_failure orelse content.error_not_image,
            self.file_path orelse self.location orelse "",
        );
        return;
    }

    // The page always sends what it currently knows; a natural size of zero is
    // a gesture message, not a picture that shrank to nothing.
    var geom = self.image_geometry;
    if (msg.natural_w > 0 and msg.natural_h > 0) {
        geom.natural_w = msg.natural_w;
        geom.natural_h = msg.natural_h;
        geom.kind = if (msg.vector) .vector else .raster;
    }
    if (msg.viewport_w > 0 and msg.viewport_h > 0) {
        geom.viewport_w = msg.viewport_w;
        geom.viewport_h = msg.viewport_h;
    }
    if (msg.dpr > 0) geom.dpr = msg.dpr;
    self.image_geometry = geom;

    const zoom = switch (msg.event) {
        // A fresh picture opens at best-fit; a reload that came back at the
        // same pixel size keeps the zoom the user had chosen (T3532).
        .loaded => kept: {
            const kept = viewer_image.keptZoom(self.image_previous, geom);
            self.image_previous = null;
            break :kept kept orelse geom.fitZoom();
        },
        // A pane resize (or a move to a display at another scale) re-fits only
        // if the user had not chosen a zoom of their own. Otherwise their zoom
        // is re-derived from the new geometry, because `unitScale` changed and
        // 100% has to stay 100%.
        .viewport => if (self.image_fitting) geom.fitZoom() else geom.clamp(self.image_zoom),
        .toggle => geom.doubleClickZoom(self.image_zoom),
        .zoom_in => geom.stepped(self.image_zoom, .zoom_in),
        .zoom_out => geom.stepped(self.image_zoom, .zoom_out),
        .reset => geom.stepped(self.image_zoom, .reset),
        .failed => unreachable, // answered above
    };
    self.image_zoom = zoom;
    self.image_fitting = geom.isFit(zoom);
    self.pushImageTransform(alloc);

    // The acceptance script's oracle (T1183): this pane is a browser surface
    // on a background test desktop, so nothing can be read off the screen. The
    // pane states what it decided instead — which is the whole of what the
    // validation criteria assert.
    log.info(
        "viewer image pane={s} event={s} natural={d}x{d} viewport={d}x{d} dpr={d} kind={s} zoom={d:.4} fit={d:.4} fitting={} scale={d:.4}",
        .{
            self.paneId(),
            @tagName(msg.event),
            geom.natural_w,
            geom.natural_h,
            geom.viewport_w,
            geom.viewport_h,
            geom.dpr,
            @tagName(geom.kind),
            zoom,
            geom.fitZoom(),
            self.image_fitting,
            geom.cssScale(zoom),
        },
    );
}

fn pushImageTransform(self: *ViewerPane, alloc: Allocator) void {
    const js = content.setImageTransformCall(
        alloc,
        self.image_geometry.cssScale(self.image_zoom),
        self.image_fitting,
    ) catch return;
    defer alloc.free(js);
    self.executeScript(alloc, js);
}

/// A ctrl+plus / ctrl+minus / ctrl+0 chord landing on an image pane (T1183).
/// Returns false when the pane is not showing a picture, which is the caller's
/// cue to zoom the PAGE the way it always has.
///
/// The chord is routed back through the page rather than answered here so
/// there is exactly one path from a request to a scale: the page re-measures
/// its viewport on the way past, which a keyboard zoom taken straight out of
/// stale geometry would skip.
fn imageZoomChord(self: *ViewerPane, alloc: Allocator, action: viewer_accel.ZoomAction) bool {
    if (self.mode != .image) return false;
    const name = switch (action) {
        .zoom_in => "zoom_in",
        .zoom_out => "zoom_out",
        .reset => "reset",
    };
    const js = std.fmt.allocPrint(alloc, "window.__viewer.imageZoom(\"{s}\")", .{name}) catch return true;
    defer alloc.free(js);
    self.executeScript(alloc, js);
    return true;
}

fn injectError(self: *ViewerPane, alloc: Allocator, title: []const u8, detail: []const u8) void {
    log.warn("viewer file error: {s} ({s})", .{ title, detail });
    const js = content.setErrorCall(alloc, title, detail) catch return;
    defer alloc.free(js);
    self.executeScript(alloc, js);
}

fn executeScript(self: *ViewerPane, alloc: Allocator, js: []const u8) void {
    // Every small call goes through here — a gutter number, an error card, a
    // scroll request — where one extra copy of a few dozen bytes costs
    // nothing. A whole DOCUMENT does not come this way: `renderFileContent`
    // escapes straight into UTF-16 and calls `executeScriptWide` (T389).
    const wide = std.unicode.utf8ToUtf16LeAllocZ(alloc, js) catch {
        log.warn("could not widen the viewer content script", .{});
        return;
    };
    defer alloc.free(wide);
    self.executeScriptWide(alloc, wide);
}

/// Hand WebView2 a script that is already UTF-16. The widening is a full copy
/// of whatever is being injected, so the one caller that injects a whole file
/// builds its buffer this way from the start (T389).
fn executeScriptWide(self: *ViewerPane, alloc: Allocator, wide: [:0]const u16) void {
    const c = self.controller orelse return;
    const p = self.pending orelse return;
    const web = c.coreWebView() orelse return;
    defer web.release();
    self.wakeForWork(web);

    const handler = ExecuteScriptCompletedHandler.create(alloc, p) catch return;
    p.refs += 1;
    defer handler.release();
    _ = web.executeScript(wide.ptr, @ptrCast(handler));
}

/// Serve one request the bundled template or a rendered page made. Runs on the
/// GUI thread, off the message loop. Everything that touches the disk - the
/// resolution's `stat` probes and the read - runs on the resource worker
/// (T3245), the request parked on its deferral: on a slow or network path
/// either one stalled every terminal in the window.
fn onWebResourceRequested(
    p: *Pending,
    sender: ?*iface.ICoreWebView2,
    args: ?*iface.ICoreWebView2WebResourceRequestedEventArgs,
) com.HRESULT {
    _ = sender;
    const a = args orelse return com.S_OK;
    const self = p.pane orelse return com.S_OK;
    self.wait_progress +%= 1;
    const env = self.env orelse return com.S_OK;
    const alloc = p.alloc;

    const req = a.request() orelse return com.S_OK;
    defer req.release();
    const raw = req.uriRaw() orelse return com.S_OK;
    defer w32.CoTaskMemFree(@ptrCast(raw));

    var uri_buf: [4096]u8 = undefined;
    // All or nothing (T990): a WebView2 request URI has no length bound we
    // control, and half a URI would be resolved against the page root as if
    // the page had asked for it. Too long is simply not ours to serve.
    const uri_len = utf16_text.toUtf8AllOrNothing(&uri_buf, std.mem.span(raw));
    if (uri_len == 0) return com.S_OK;
    const uri = uri_buf[0..uri_len];
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;

    // The PAGE host first (T601), and served from its own root alone: the
    // viewed file's directory, recursively. It deliberately does NOT fall
    // through to the bundled-assets tier — a page asking for `viewer.css` must
    // get its own or nothing, never ours.
    if (content.pageRequestPath(&path_buf, uri)) |rel| {
        self.servePageResource(env, a, alloc, req, rel);
        return com.S_OK;
    }

    const rel = content.requestPath(&path_buf, uri) orelse {
        // Not ours after all: leave the request alone rather than answering it
        // with a 404 we have no business sending.
        return com.S_OK;
    };

    // The image pane's own picture (T1183), which is the viewed FILE rather
    // than anything the 3-tier resolver could find: the sentinel path exists
    // so a basename never has to survive a round trip through a URL, and
    // `no_store` plus the revision query is what makes `+reload` re-fetch.
    if (self.mode == .image and std.mem.eql(u8, rel, content.image_resource_path)) {
        self.serveImage(env, a, alloc);
        return com.S_OK;
    }

    const job = ViewerResourceServe.makeJob(alloc, .template, rel, null) orelse {
        self.respond(env, a, alloc, "", "text/plain", 404, not_found_reason, .default);
        return com.S_OK;
    };
    self.addTemplateCandidates(alloc, rel, job);
    self.serveJob(env, a, alloc, job);
    return com.S_OK;
}

/// Answer `job` from the resource worker, or - when the request cannot be
/// parked (no window yet, a refused deferral) - right here, as every request
/// was answered before T3245.
fn serveJob(
    self: *ViewerPane,
    env: *iface.ICoreWebView2Environment,
    a: *iface.ICoreWebView2WebResourceRequestedEventArgs,
    alloc: Allocator,
    job: *ViewerResourceServe.Job,
) void {
    if (self.resource_serve) |*serve| {
        if (serve.request(job, a)) return;
        job.slow = serve.slow;
    }
    defer job.finish();
    job.run();
    self.answerResource(env, a, alloc, job);
}

/// The resource worker's completion (T3245): answer every finished request.
fn completeResources(self: *ViewerPane) void {
    const serve = if (self.resource_serve) |*s| s else return;
    while (serve.takeDone()) |job| {
        defer job.finish();
        const p = self.pending orelse continue;
        const env = self.env orelse continue;
        const a = job.args orelse continue;
        self.answerResource(env, a, p.alloc, job);
    }
}

/// Turn a finished resource job into its response and log line. The log lines
/// are the ones these requests always produced (the acceptance harnesses read
/// them), plus `parked=`, which says the answer came off the worker.
fn answerResource(
    self: *ViewerPane,
    env: *iface.ICoreWebView2Environment,
    a: *iface.ICoreWebView2WebResourceRequestedEventArgs,
    alloc: Allocator,
    job: *ViewerResourceServe.Job,
) void {
    const rel = job.rel;
    const mime = content.mimeType(content.extension(rel));
    const shown = job.resolvedPath() orelse rel;
    // Chromium asks every origin for a favicon it was never offered, so that
    // one miss is expected and would otherwise put a warning in the log on
    // every single page load.
    const favicon = std.mem.eql(u8, rel, "favicon.ico");
    switch (job.kind) {
        .template => {
            switch (job.result) {
                .not_found => if (!favicon) log.warn("viewer resource not found: {s}", .{rel}),
                .served => {
                    if (job.takeStream()) |stream| {
                        defer stream.release();
                        self.respondStream(env, a, alloc, stream, mime, 200, ok_reason, .default, "");
                        log.info("viewer resource pane={s} served={s} bytes={d} serve_ms={d} parked={}", .{
                            self.paneId(), rel, job.len, job.serve_ms, job.parked(),
                        });
                        return;
                    }
                    log.warn("viewer resource is unreadable: {s}", .{shown});
                },
                .unreadable, .too_large, .unsatisfiable, .changed => log.warn("viewer resource is unreadable: {s}", .{shown}),
            }
            self.respond(env, a, alloc, "", "text/plain", 404, not_found_reason, .default);
        },
        .page => self.answerPageResource(env, a, alloc, job, mime, shown, favicon),
    }
}

const ok_reason = std.unicode.utf8ToUtf16LeStringLiteral("OK");
const not_found_reason = std.unicode.utf8ToUtf16LeStringLiteral("Not Found");

/// Answer one request a rendered `.html` page made (T601), from the pane's read
/// grant and nothing else.
///
/// One tier, not three: `candidateUnder` against `html_root`, which is exactly
/// the "the file's own directory, recursively" grant Mac passes to
/// `loadFileURL(allowingReadAccessTo:)`. A page reaching UP out of its folder
/// (`../shared/app.css`) is refused, which is the documented cost of a
/// narrow-by-default grant: widening one later is easy, taking one back is not.
///
/// Every answer is `no-store`. A local page is edited and re-saved while it is
/// on screen, so a cached response is a wrong answer that looks exactly like a
/// right one — and it is what lets a plain in-place reload (which keeps the
/// reader's scroll) still show the bytes now on disk.
/// Answer the image pane's request for its own picture (T1183) — the viewed
/// file, straight off disk, with the MIME type its extension names.
///
/// A read failure is answered with a 404 rather than silently: the page's
/// `<img>` fires `error`, which comes back up as `failed` and puts the same
/// card on screen every other unreadable file gets.
fn serveImage(
    self: *ViewerPane,
    env: *iface.ICoreWebView2Environment,
    a: *iface.ICoreWebView2WebResourceRequestedEventArgs,
    alloc: Allocator,
) void {
    const path = self.file_path orelse {
        self.respond(env, a, alloc, "", "text/plain", 404, not_found_reason, .no_store);
        return;
    };

    // The `wic` route (T1234) branches BEFORE the file is read (T3043): WIC
    // opens the file itself, so reading it here only bought a 32-byte sniff
    // for the failure card - at the price of up to 32 MB on the GUI thread.
    // And the decode runs on a worker, the request parked on a deferral, so a
    // phone photo no longer stalls every pane in the window while it decodes.
    if (self.image_route == .wic) {
        if (self.image_decode) |*decoder| {
            if (decoder.request(path, self.image_revision, a)) return;
        }
        // No host window yet, or the runtime refused the deferral: decode
        // inline, which is what this route always did.
        const job = ViewerImageDecode.makeJob(alloc, path, self.image_revision, a, false) orelse {
            self.respond(env, a, alloc, "", "text/plain", 404, not_found_reason, .no_store);
            return;
        };
        defer job.finish();
        job.run();
        self.answerImageWith(env, a, alloc, job);
        return;
    }

    // The browser decodes the file as it is on disk, so it is read straight
    // into the response stream rather than through a heap copy (T3044). The
    // other routes transcode, and need the bytes in hand.
    if (self.image_route == .browser) {
        const mime = content.mimeType(content.extension(path));
        const size: ?u64 = served: {
            const f = std.fs.cwd().openFile(path, .{}) catch break :served null;
            defer f.close();
            const n = (f.stat() catch break :served null).size;
            if (n > content.max_file_bytes) break :served null;
            if (!self.respondFile(env, a, alloc, f, 0, n, mime, 200, ok_reason, .no_store, "")) break :served null;
            break :served n;
        };
        const n = size orelse {
            log.warn("viewer image is unreadable: {s}", .{path});
            self.respond(env, a, alloc, "", "text/plain", 404, not_found_reason, .no_store);
            return;
        };
        log.info(
            "viewer image served pane={s} rev={d} bytes={d} mime={s} route={s}",
            .{ self.paneId(), self.image_revision, n, mime, @tagName(self.image_route) },
        );
        return;
    }
    const file = std.fs.cwd().readFileAlloc(alloc, path, content.max_file_bytes) catch {
        log.warn("viewer image is unreadable: {s}", .{path});
        self.respond(env, a, alloc, "", "text/plain", 404, not_found_reason, .no_store);
        return;
    };
    defer alloc.free(file);

    // Only `icns` reaches here: `wic` (T3043) and `browser` (T3044) answered
    // above, neither through a heap copy of the file.
    const served: ?[]const u8 = switch (self.image_route) {
        .icns => viewer_image.icnsBestPng(file),
        .browser, .wic => unreachable,
    };
    const bytes = served orelse {
        log.warn("viewer image cannot be decoded: {s} route={s}", .{ path, @tagName(self.image_route) });
        self.respond(env, a, alloc, "", "text/plain", 404, not_found_reason, .no_store);
        return;
    };
    const mime = "image/png";
    // The acceptance script's proof that the picture was FETCHED rather than
    // rendered as text: a source view never asks for the file a second time
    // through the page's own origin. The MIME rides along because
    // `application/octet-stream` is a download, not a picture, and that is the
    // failure an extension the table forgot would produce; the route says
    // whether the browser or this side decoded it.
    log.info(
        "viewer image served pane={s} rev={d} bytes={d} mime={s} route={s}",
        .{ self.paneId(), self.image_revision, bytes.len, mime, @tagName(self.image_route) },
    );
    self.respond(env, a, alloc, bytes, mime, 200, ok_reason, .no_store);
}

/// Answer a parked `wic` request from its finished decode (T3043), on the GUI
/// thread. The caller `finish`es the job, which completes the deferral.
fn answerImage(self: *ViewerPane, alloc: Allocator, job: *ViewerImageDecode.Job) void {
    const env = self.env orelse return;
    const a = job.args orelse return;
    self.answerImageWith(env, a, alloc, job);
}

/// The `wic` route's answer, parked or inline: the decoded `.bmp` as the
/// response body, or a 404 that puts the failure card up.
fn answerImageWith(
    self: *ViewerPane,
    env: *iface.ICoreWebView2Environment,
    a: *iface.ICoreWebView2WebResourceRequestedEventArgs,
    alloc: Allocator,
    job: *ViewerImageDecode.Job,
) void {
    const len = job.len;
    const stream = job.takeStream() orelse {
        // A 404 fires the `<img>`'s `error`, which comes back as `failed` and
        // puts the card up - titled with the codec to install when the file is
        // a real HEIF/AVIF AND no installed codec recognised it. A corrupt
        // photo on a machine that has the extension gets the plain card, not
        // an instruction to install what is already there.
        if (job.why == .no_codec) {
            if (viewer_image.missingCodec(job.sniff[0..job.sniff_len])) |codec| {
                self.image_failure = codec.title();
            }
        }
        log.warn("viewer image cannot be decoded: {s} route=wic", .{job.path});
        self.respond(env, a, alloc, "", "text/plain", 404, not_found_reason, .no_store);
        return;
    };
    defer stream.release();
    log.info(
        "viewer image served pane={s} rev={d} bytes={d} mime=image/bmp route=wic decode_ms={d} parked={}",
        .{ self.paneId(), job.revision, len, job.decode_ms, job.deferral != null },
    );
    self.respondStream(env, a, alloc, stream, "image/bmp", 200, ok_reason, .no_store, "");
}

fn servePageResource(
    self: *ViewerPane,
    env: *iface.ICoreWebView2Environment,
    a: *iface.ICoreWebView2WebResourceRequestedEventArgs,
    alloc: Allocator,
    req: *iface.ICoreWebView2WebResourceRequest,
    rel: []const u8,
) void {
    const root = self.html_root orelse {
        // No grant means no page: a request on this host with nothing behind it
        // is a stale load from a pane that has since moved on.
        self.respond(env, a, alloc, "", "text/plain", 404, not_found_reason, .no_store);
        return;
    };
    var range_buf: [256]u8 = undefined;
    const range = requestRange(req, &range_buf);
    const job = ViewerResourceServe.makeJob(alloc, .page, rel, range) orelse {
        self.respond(env, a, alloc, "", "text/plain", 404, not_found_reason, .no_store);
        return;
    };
    job.addCandidate(content.candidateUnder(alloc, root, rel) catch null);
    self.serveJob(env, a, alloc, job);
}

/// A finished page resource job's response (T601/T1580). Every answer is
/// `no-store` (see `servePageResource`).
fn answerPageResource(
    self: *ViewerPane,
    env: *iface.ICoreWebView2Environment,
    a: *iface.ICoreWebView2WebResourceRequestedEventArgs,
    alloc: Allocator,
    job: *ViewerResourceServe.Job,
    mime: []const u8,
    shown: []const u8,
    favicon: bool,
) void {
    const rel = job.rel;
    const size = job.size;
    switch (job.result) {
        .not_found => if (!favicon) log.warn("viewer page resource not found or outside its grant: {s}", .{rel}),
        .unreadable => log.warn("viewer page resource is unreadable: {s}", .{shown}),
        // The file shrank under the read: the size the plan was built on is no
        // longer true, and a short body would contradict its own
        // Content-Range. Refuse rather than answer with a lie.
        .changed => log.warn("viewer page resource changed while reading: {s}", .{shown}),
        .too_large => log.warn("viewer page resource is unreadable or too large to serve whole: {s}", .{shown}),
        .unsatisfiable => {
            const extra = byte_range.headers(alloc, job.plan, size) catch return;
            defer alloc.free(extra);
            log.info(
                "viewer page pane={s} served={s} range={s} status=416 size={d}",
                .{ self.paneId(), rel, job.range orelse "", size },
            );
            self.respondWith(env, a, alloc, "", mime, 416, range_not_satisfiable_reason, .no_store, extra);
            return;
        },
        .served => served: {
            const extra = byte_range.headers(alloc, job.plan, size) catch return;
            defer alloc.free(extra);
            const stream = job.takeStream() orelse {
                log.warn("viewer page resource is unreadable: {s}", .{shown});
                break :served;
            };
            defer stream.release();
            switch (job.plan) {
                // A media element seeks by asking for a byte range (T1580).
                // Only the slice it asked for was read, so a clip larger than
                // the whole-file ceiling still plays: each `206` is capped, and
                // the engine asks again.
                .partial => |span| {
                    self.respondStream(env, a, alloc, stream, mime, 206, partial_content_reason, .no_store, extra);
                    log.info(
                        "viewer page pane={s} served={s} bytes={d} mime={s} range={d}-{d}/{d} status=206 parked={}",
                        .{ self.paneId(), rel, span.len(), mime, span.start, span.end, size, job.parked() },
                    );
                },
                // A subresource request is proof the page was PARSED as HTML:
                // a document rendered as source never asks for its own
                // stylesheet. That is what the acceptance harness reads, so it
                // is logged at info rather than debug. The MIME rides along
                // for the same reason it does on the image path (T750): the
                // failure a missing table row produces is a correct-looking
                // 200 carrying `application/octet-stream`.
                .whole, .unsatisfiable => {
                    self.respondStream(env, a, alloc, stream, mime, 200, ok_reason, .no_store, extra);
                    log.info(
                        "viewer page pane={s} served={s} bytes={d} mime={s} parked={}",
                        .{ self.paneId(), rel, size, mime, job.parked() },
                    );
                },
            }
            return;
        },
    }
    self.respond(env, a, alloc, "", "text/plain", 404, not_found_reason, .no_store);
}

const partial_content_reason = std.unicode.utf8ToUtf16LeStringLiteral("Partial Content");
const range_not_satisfiable_reason = std.unicode.utf8ToUtf16LeStringLiteral("Range Not Satisfiable");

/// The request's `Range` header as UTF-8 in `buf`, or null when it carries
/// none. One that does not fit is treated as absent: the whole file is always
/// a correct answer, just not a seekable one.
fn requestRange(req: *iface.ICoreWebView2WebResourceRequest, buf: []u8) ?[]const u8 {
    const hdrs = req.headers() orelse return null;
    defer hdrs.release();
    const raw = hdrs.valueRaw(std.unicode.utf8ToUtf16LeStringLiteral("Range")) orelse return null;
    defer w32.CoTaskMemFree(@ptrCast(raw));
    const n = utf16_text.toUtf8AllOrNothing(buf, std.mem.span(raw));
    if (n == 0) return null;
    return buf[0..n];
}

/// The 3-tier resolution (design §6, Mac's `ViewerSchemeHandler.resolve`):
/// bundled assets, then the viewed file's directory, then an absolute
/// reference the document wrote itself. Returns the first candidate that is a
/// readable FILE — a directory is not a resource, and answering with one would
/// be a read error dressed up as a hit. Caller owns the result.
fn resolveResource(self: *ViewerPane, alloc: Allocator, rel: []const u8) ?[]u8 {
    const job = ViewerResourceServe.makeJob(alloc, .template, rel, null) orelse return null;
    defer job.finish();
    self.addTemplateCandidates(alloc, rel, job);
    const i = ViewerResourceServe.firstFile(job.candidates[0..job.count]) orelse return null;
    return alloc.dupe(u8, job.candidates[i].?) catch null;
}

/// The three tiers' candidates for `rel`, in order, onto `job` - the strings
/// only. Which of them is a file is the worker's question (T3245): a `stat` on
/// a slow path is exactly what the GUI thread must not wait for.
fn addTemplateCandidates(self: *ViewerPane, alloc: Allocator, rel: []const u8, job: *ViewerResourceServe.Job) void {
    if (self.resources_dir) |root| job.addCandidate(content.candidateUnder(alloc, root, rel) catch null);
    const base = if (self.file_path) |p| content.baseDirectory(p) else null;
    if (base) |root| {
        job.addCandidate(content.candidateUnder(alloc, root, rel) catch null);
        job.addCandidate(content.rootedCandidate(alloc, root, rel) catch null);
    }
}

pub fn takeIfFile(self: *ViewerPane, alloc: Allocator, candidate: ?[]u8) ?[]u8 {
    _ = self;
    const path = candidate orelse return null;
    const stat = std.fs.cwd().statFile(path) catch {
        alloc.free(path);
        return null;
    };
    if (stat.kind != .file) {
        alloc.free(path);
        return null;
    }
    return path;
}

/// Answer an intercepted request with `bytes`.
///
/// The body has to be an `IStream`, which is what `CreateWebResourceResponse`
/// takes, and `CreateStreamOnHGlobal` leaves the seek pointer where `Write`
/// left it — at the END. Rewinding is not tidiness: without it the response is
/// a zero-byte body that reports success, which renders as a blank page with
/// no error anywhere.
const Caching = enum { default, no_store };

fn respond(
    self: *ViewerPane,
    env: *iface.ICoreWebView2Environment,
    args: *iface.ICoreWebView2WebResourceRequestedEventArgs,
    alloc: Allocator,
    bytes: []const u8,
    mime: []const u8,
    status: i32,
    reason: [*:0]const u16,
    caching: Caching,
) void {
    self.respondWith(env, args, alloc, bytes, mime, status, reason, caching, "");
}

/// `respond` plus `extra`: further header lines, each led by CRLF (the byte
/// range headers of T1580).
fn respondWith(
    self: *ViewerPane,
    env: *iface.ICoreWebView2Environment,
    args: *iface.ICoreWebView2WebResourceRequestedEventArgs,
    alloc: Allocator,
    bytes: []const u8,
    mime: []const u8,
    status: i32,
    reason: [*:0]const u16,
    caching: Caching,
    extra: []const u8,
) void {
    var stream_ptr: ?*anyopaque = null;
    if (com.failed(w32.CreateStreamOnHGlobal(null, 1, &stream_ptr))) return;
    const stream: *iface.IStream = @ptrCast(@alignCast(stream_ptr orelse return));
    defer stream.release();
    if (!stream.writeAll(bytes)) return;
    if (!stream.rewind()) return;
    self.respondStream(env, args, alloc, stream, mime, status, reason, caching, extra);
}

/// Bytes `offset .. offset+len` of `file`, read straight into the memory of a
/// fresh response stream (T3044).
///
/// Before this every served file was read into a heap buffer and then
/// `Write`-copied into the stream, so a resource cost twice its size for the
/// length of the request — 64 MB for a 32 MB page asset. Sizing the stream
/// first and filling its block in place holds it once. The file is read with
/// the handle the caller already opened, which `std.fs` opens sharing read,
/// write AND delete, so an editor saving the file mid-request is never
/// refused the way a share-deny stream would refuse it.
///
/// `error.Changed` is a short read: the file shrank under us, and a body
/// shorter than the size its headers were planned from must not be sent.
fn fileStream(file: std.fs.File, offset: u64, len: u64) error{ Stream, Read, Changed }!*iface.IStream {
    if (len > std.math.maxInt(usize)) return error.Stream;
    var stream_ptr: ?*anyopaque = null;
    if (com.failed(w32.CreateStreamOnHGlobal(null, 1, &stream_ptr))) return error.Stream;
    const stream: *iface.IStream = @ptrCast(@alignCast(stream_ptr orelse return error.Stream));
    errdefer stream.release();
    if (len == 0) return stream;
    // A fresh stream's seek pointer is 0 and `SetSize` does not move it, so
    // the body is readable from its start with no rewind.
    if (!stream.setSize(len)) return error.Stream;
    var hglobal: ?*anyopaque = null;
    if (com.failed(w32.GetHGlobalFromStream(@ptrCast(stream), &hglobal))) return error.Stream;
    const h = hglobal orelse return error.Stream;
    const mem = w32.GlobalLock(h) orelse return error.Stream;
    defer _ = w32.GlobalUnlock(h);
    const want: usize = @intCast(len);
    const got = file.preadAll(mem[0..want], offset) catch return error.Read;
    if (got != want) return error.Changed;
    return stream;
}

/// Answer with bytes `offset .. offset+len` of `file` (T3044). False when the
/// body could not be built — nothing has been answered then, and the caller
/// answers instead (a `404`, as every other unreadable resource gets).
fn respondFile(
    self: *ViewerPane,
    env: *iface.ICoreWebView2Environment,
    args: *iface.ICoreWebView2WebResourceRequestedEventArgs,
    alloc: Allocator,
    file: std.fs.File,
    offset: u64,
    len: u64,
    mime: []const u8,
    status: i32,
    reason: [*:0]const u16,
    caching: Caching,
    extra: []const u8,
) bool {
    const stream = fileStream(file, offset, len) catch return false;
    defer stream.release();
    self.respondStream(env, args, alloc, stream, mime, status, reason, caching, extra);
    return true;
}

/// `respondWith` for a body that is already a stream, rewound - the image
/// decoder's, which was written in place and must not be copied again (T3043).
fn respondStream(
    self: *ViewerPane,
    env: *iface.ICoreWebView2Environment,
    args: *iface.ICoreWebView2WebResourceRequestedEventArgs,
    alloc: Allocator,
    stream: *iface.IStream,
    mime: []const u8,
    status: i32,
    reason: [*:0]const u16,
    caching: Caching,
    extra: []const u8,
) void {
    _ = self;
    // The runtime parses a CRLF-joined header block, not a single header.
    const headers = std.fmt.allocPrint(alloc, "Content-Type: {s}{s}{s}", .{
        mime,
        switch (caching) {
            .default => "",
            .no_store => "\r\nCache-Control: no-store",
        },
        extra,
    }) catch return;
    defer alloc.free(headers);
    const headers_w = std.unicode.utf8ToUtf16LeAllocZ(alloc, headers) catch return;
    defer alloc.free(headers_w);

    const response = env.createWebResourceResponse(stream, status, reason, headers_w.ptr) orelse {
        log.warn("CreateWebResourceResponse failed", .{});
        return;
    };
    defer response.release();
    _ = args.setResponse(response);
}

/// Push the OS color scheme into the page (T90a design §14). Called for every
/// pane by `Window.reportColorScheme`, and again for this pane as soon as its
/// controller arrives.
pub fn setColorScheme(self: *ViewerPane, dark: bool) void {
    self.color_scheme = if (dark) .dark else .light;
    self.refreshScheme();
}

/// Re-push the page's scheme and re-derive the chrome that follows it.
fn refreshScheme(self: *ViewerPane) void {
    self.applyColorScheme();
    // The bar's palette derives from the pane background, which does not
    // move with the OS scheme — but re-deriving here is cheap and keeps the
    // chrome honest if a config reload ever changes the background underneath.
    if (self.nav) |nav| nav.applyTheme();
    // The TOC card's palette DOES follow the scheme: it sits on the document,
    // whose background is the page's own light/dark.
    if (self.toc) |panel| panel.applyTheme();
}

fn applyColorScheme(self: *ViewerPane) void {
    const c = self.controller orelse return;
    const web = c.coreWebView() orelse return;
    defer web.release();
    // A runtime older than revision 13 has no profile to set it on. AUTO
    // (follow the OS) is the documented degrade and it is nearly right, so
    // this is a debug log, not a warning.
    const v13 = web.queryV13() orelse {
        log.debug("runtime has no ICoreWebView2_13; color scheme stays AUTO", .{});
        return;
    };
    defer v13.release();
    const profile = v13.profile() orelse return;
    defer profile.release();
    _ = profile.setPreferredColorScheme(self.pageScheme());
}

/// The scheme the page is told: the OS's, or on glass the sheet's, since
/// that is what its ink sits on (`viewer_glass.pageScheme`, T1885).
pub fn pageScheme(self: *const ViewerPane) iface.PreferredColorScheme {
    return viewer_glass.pageScheme(iface.PreferredColorScheme, self.color_scheme, self.glass != null, self.bg);
}

/// Whether the page is see-through over the glass sheet right now (Mac
/// `ViewerView.drawsOnGlass`).
pub fn drawsOnGlass(self: *const ViewerPane) bool {
    return viewer_glass.drawsOnGlass(self.glass != null, self.mode);
}

/// Take this pane's slice of the desk, or (null) leave glass (T1885). The
/// window calls this on every desk paint, so only a change does anything:
/// a new slice repaints the sheet, and going on or off glass also turns
/// the page see-through or back and moves its scheme.
pub fn setGlassBackdrop(self: *ViewerPane, spec: ?pane_elevation.GlassBackdrop) void {
    if (std.meta.eql(self.glass, spec)) return;
    const was_on = self.glass != null;
    self.glass = spec;
    if (was_on != (spec != null)) {
        self.applyGlass();
        self.refreshScheme();
    }
    // Off glass nothing paints the sheet, so its pixels go (T3041); on it,
    // a new slice is a new sheet everywhere.
    if (spec == null) self.releaseGlassBuf();
    self.glass_full_due = true;
    if (self.hwnd) |h| _ = w32.InvalidateRect(h, null, 0);
    // The nav bar is a material over the same slice (T1916), and a child is
    // not repainted by its parent's invalidation.
    if (self.nav) |nav| _ = w32.InvalidateRect(nav.hwnd, null, 0);
}

/// Assign the content mode, keeping the web view's background in step when
/// that moves the page on or off the sheet (a website opened from a
/// markdown pane keeps its own white).
fn setMode(self: *ViewerPane, m: content.Mode) void {
    const was = self.drawsOnGlass();
    self.mode = m;
    // A template page is named by its file and wears the kind glyph (T4275,
    // Mac `didCommit`): whatever the live page before it said goes now.
    if (!m.isLivePage() and (self.page_title_len > 0 or self.favicon != null)) {
        self.page_title_len = 0;
        self.clearFavicon();
        self.notifyHeader();
    }
    if (self.drawsOnGlass() != was) self.applyGlass();
}

/// Mac `ViewerView.applyGlass`: the web view paints nothing under a page on
/// the sheet - WebView2 then shows the host's pixels, where the sheet is -
/// and the template drops its own background.
fn applyGlass(self: *ViewerPane) void {
    const clear = self.drawsOnGlass();
    if (self.controller) |c| {
        if (c.queryV3()) |c3| {
            defer c3.release();
            const want = viewer_glass.defaultBackground(clear);
            if (!c3.setDefaultBackgroundColor(.{ .a = want.a, .r = want.r, .g = want.g, .b = want.b })) {
                log.warn("viewer glass: DefaultBackgroundColor refused; the page stays opaque", .{});
            }
        } else {
            log.debug("runtime has no ICoreWebView2Controller2; the page stays opaque on glass", .{});
        }
    }
    self.pushGlassToPage();
    self.glass_full_due = true;
    // On glass the page is see-through: no backdrop behind it (T4152).
    if (self.comp_visual != null) self.placeCompPage();
    if (self.hwnd) |h| _ = w32.InvalidateRect(h, null, 0);
}

/// The template's own background yields to the sheet (`viewer.css`
/// `html.pane-glass`). Again on every load, since a fresh document starts
/// without the class.
fn pushGlassToPage(self: *ViewerPane) void {
    if (!self.page_loaded or !self.mode.usesTemplate()) return;
    const p = self.pending orelse return;
    self.executeScript(p.alloc, viewer_glass.classToggleJs(self.drawsOnGlass()));
}

/// Re-read the host window's DPI and push it as the rasterization scale. A
/// pane in a PARKED workspace takes that workspace's scale instead - the one
/// it will be shown at - because its host sits under the park host on the
/// primary monitor (T3218; `window_broadcast.initialScale`, as T3203 does for
/// terminals). Without that, a viewer born or moved into a hidden workspace
/// rendered at the primary monitor's scale and re-rasterized when first shown.
pub fn readScale(self: *ViewerPane) void {
    const h = self.hwnd orelse return;
    const parked: ?f32 = if (self.parked_scale) |f| f(self) else null;
    const scale = window_broadcast.initialScale(
        parked != null,
        parked orelse 0,
        w32.GetDpiForWindow(h),
        self.scale,
    );
    if (scale == self.scale) return;
    self.scale = scale;
    self.pushRasterizationScale();
}

/// Adopt the DPI the host window's `WM_DPICHANGED` carried (T1579). The
/// bounds sync that DPI change causes re-reads it too; this covers the move
/// that leaves the window's size unchanged and so syncs nothing.
pub fn setDpi(self: *ViewerPane, dpi: u32) void {
    if (dpi == 0) return;
    const scale = @as(f32, @floatFromInt(dpi)) / 96.0;
    if (scale == self.scale) return;
    self.scale = scale;
    self.pushRasterizationScale();
}

fn pushRasterizationScale(self: *ViewerPane) void {
    const c = self.controller orelse return;
    const c3 = c.queryV3() orelse return;
    defer c3.release();
    _ = c3.setRasterizationScale(self.scale);
}

// -------------------------------------------------------------------------
// Hero-mode thumbnails (T397)
// -------------------------------------------------------------------------

/// `ICoreWebView2CapturePreviewCompletedHandler`. One-shot, created per
/// capture; the `Pending` token is what makes it safe for a pane to be closed
/// while the browser process is still encoding.
const CapturePreviewHandler = com.CallbackOwning(
    iface.IID_CapturePreviewCompletedHandler,
    onCapturePreviewCompleted,
    releaseSnapCapture,
);

/// One capture's context: the pane token every hop shares, plus the
/// generation the capture was started under (T1423). Owned by the handler and
/// freed with it, token reference included.
const SnapCapture = struct {
    pending: *Pending,
    gen: u32,
};

fn releaseSnapCapture(cap: *SnapCapture) void {
    const p = cap.pending;
    p.alloc.destroy(cap);
    p.release();
}

/// Ask the browser for a thumbnail at `w`x`h` device pixels, if `sched` says
/// one is due (T1423). True when a capture was started.
///
/// Called from the carousel's 150ms heartbeat like a terminal's, and declines
/// most of those calls: nothing to capture into without a controller, nothing
/// to gain while one is already in flight, nothing while the user is driving
/// the window, and nothing when the last one was asked for under a second ago
/// at this same size. The transport is why a viewer's idle cadence is not the
/// terminal's: a snapshot is a full-page PNG *painted and encoded* by the
/// browser process (`CapturePreview` has no size parameter) and *decoded* by
/// GDI+ on our GUI thread. The paint is what competed with a scroll in the
/// hero pane, which is why `sched` holds every capture while the window is
/// busy rather than merely spacing them out.
pub fn heroSnapRequest(
    self: *ViewerPane,
    w: u32,
    h: u32,
    sched: *const hero_snap_schedule.Scheduler,
    now: i64,
) bool {
    if (w == 0 or h == 0) return false;
    const want_w: i32 = @intCast(@min(w, @as(u32, std.math.maxInt(i32))));
    const want_h: i32 = @intCast(@min(h, @as(u32, std.math.maxInt(i32))));

    const resized = want_w != self.snap_w or want_h != self.snap_h;
    // `snap_asked_ms == 0` is "never asked": the field predates the pacing
    // module and zero is its unset value.
    const last: ?i64 = if (self.snap_asked_ms == 0) null else self.snap_asked_ms;
    // The tile is being asked for again, so a capture a release disowned
    // (T3145) is wanted after all - even when the schedule declines a new one
    // below because that capture is still in flight.
    self.snap_release_pending = false;
    if (!sched.shouldCaptureTile(now, .viewer, last, self.snap_in_flight_since_ms, resized, self.snap_unchanged)) return false;
    if (self.snap_in_flight_since_ms != null) log.warn(
        "viewer thumbnail capture outstanding for {d}ms; presumed lost, asking again",
        .{now - self.snap_in_flight_since_ms.?},
    );
    self.snap_in_flight_since_ms = null;
    self.exact_want = null;
    self.exact_landed = false;
    self.snap_w = want_w;
    self.snap_h = want_h;
    // Stamped on the ATTEMPT, not on success. A capture that keeps failing —
    // a runtime too old for the slot, a view with no frame yet — would
    // otherwise miss the floor entirely (there is no thumbnail, so nothing
    // says "recent") and re-ask on all seven ticks a second, forever.
    self.snap_asked_ms = now;
    return self.startSnapCapture(now);
}

/// Ask the browser for the page's last frame at the pane's full `w`x`h` for a
/// fold to carry (T2460), the way a terminal's renderer is asked (T2457). The
/// same `CapturePreview` the hero tile uses, without its pacing: a fold asks
/// once, and the frame it gets is the card for the rest of the glide. A
/// capture already in flight is taken over rather than raced - its answer is
/// decoded at the size asked here, since the decode reads `snap_w`/`snap_h`
/// when it lands. True when a frame is on its way.
pub fn glideSnapRequest(self: *ViewerPane, w: u32, h: u32) bool {
    if (w == 0 or h == 0) return false;
    // Taking over a capture a release had disowned (T3145): its answer is
    // this glide's frame now, so it must be kept when it lands.
    self.snap_release_pending = false;
    self.exact_want = null;
    self.exact_landed = false;
    self.snap_w = @intCast(@min(w, @as(u32, std.math.maxInt(i32))));
    self.snap_h = @intCast(@min(h, @as(u32, std.math.maxInt(i32))));
    const now = std.time.milliTimestamp();
    if (self.snap_in_flight_since_ms) |since| {
        if (now - since < hero_snap_schedule.stale_capture_timeout_ms) return true;
    }
    self.snap_in_flight_since_ms = null;
    self.snap_asked_ms = now;
    return self.startSnapCapture(now);
}

/// How many captures an opening card (T2635) asks for before it settles for
/// none: a page answers a capture on its next paint, so the first one or two
/// can still be of the old layout; past this the card keeps its band.
pub const exact_max_tries: u8 = 8;

/// Ask for the page's frame at the size the pane now stands at, `w` x `h`,
/// for a card opening out of its strip to carry (T2635) - a terminal's
/// `exactSnapRequest` (T2458). The pane was just resized there while hidden;
/// the capture taken is the one of the page laid out at that size, never an
/// older one, so a capture already in flight is superseded rather than taken
/// over. False while the page's bounds have not followed the window yet
/// (a held sync, T2838): the next frame asks again.
pub fn exactSnapRequest(self: *ViewerPane, w: u32, h: u32) bool {
    if (w == 0 or h == 0) return false;
    const page = self.page_rect orelse return false;
    const pw = page.right - page.left;
    const ph = page.bottom - page.top;
    if (pw <= 0 or ph <= 0) return false;
    if (pw != @as(i32, @intCast(@min(w, @as(u32, std.math.maxInt(i32)))))) return false;
    self.snap_w = @intCast(@min(w, @as(u32, std.math.maxInt(i32))));
    self.snap_h = @intCast(@min(h, @as(u32, std.math.maxInt(i32))));
    self.exact_want = .{ .w = pw, .h = ph };
    self.exact_landed = false;
    self.exact_tries = 1;
    self.snap_release_pending = false;
    const now = std.time.milliTimestamp();
    self.snap_in_flight_since_ms = null;
    self.snap_asked_ms = now;
    log.debug("viewer exact frame asked pane={s} page={d}x{d} card={d}x{d}", .{ self.paneId(), pw, ph, w, h });
    return self.startSnapCapture(now);
}

/// Whether a capture of `src_w` x `src_h` is the page at the size an opening
/// card asked for (T2635). A capture can come back a pixel off the bounds
/// under a fractional scale; one of the OLD layout is hundreds off.
pub fn exactFits(want_w: i32, want_h: i32, src_w: i32, src_h: i32) bool {
    return @abs(src_w - want_w) <= 2 and @abs(src_h - want_h) <= 2;
}

/// Keep the page rendering while its host window is hidden (T2635): a card
/// opening out of its strip carries a capture of the page at its new size,
/// and a page whose controller is hidden produces no frame to capture. The
/// host window stays off show - the card's face draws it - and `setVisible`
/// takes the pane from here either way.
pub fn renderHidden(self: *ViewerPane) void {
    if (self.visible or self.render_hidden) return;
    self.render_hidden = true;
    if (self.controller) |c| _ = c.setVisible(true);
    self.applySleep(true);
    log.debug("viewer pane {s}: page rendering hidden (opening)", .{self.paneId()});
}

/// The frame the last capture decoded: bottom-up 0x??RRGGBB pixels,
/// `snap_dib_w` x `snap_dib_h`, or null before one has (T2460).
pub fn glideFrame(self: *const ViewerPane) ?[]const u32 {
    const bits = self.snap_dib_bits orelse return null;
    if (self.snap_dib_w <= 0 or self.snap_dib_h <= 0) return null;
    const n: usize = @as(usize, @intCast(self.snap_dib_w)) * @as(usize, @intCast(self.snap_dib_h));
    const px: [*]const u32 = @ptrCast(@alignCast(bits));
    return px[0..n];
}

/// Start one `CapturePreview` into a fresh stream, decoded at `snap_w` x
/// `snap_h` when it answers. True when the runtime took it.
fn startSnapCapture(self: *ViewerPane, now: i64) bool {
    const c = self.controller orelse return false;
    const p = self.pending orelse return false;
    const web = c.coreWebView() orelse return false;
    defer web.release();
    // A suspended page paints nothing, so its capture would never answer.
    self.wakeForWork(web);

    // The stream outlives this call — the runtime writes into it on its own
    // schedule — so it hangs off the pane, which is the thing whose lifetime
    // the completion handler already has to survive.
    self.releaseSnapStream();
    var stream_ptr: ?*anyopaque = null;
    if (com.failed(w32.CreateStreamOnHGlobal(null, 1, &stream_ptr))) return false;
    const stream: *iface.IStream = @ptrCast(@alignCast(stream_ptr orelse return false));
    self.snap_stream = stream;

    const gen = self.snap_gen +% 1;
    const cap = p.alloc.create(SnapCapture) catch {
        self.releaseSnapStream();
        return false;
    };
    cap.* = .{ .pending = p, .gen = gen };
    const handler = CapturePreviewHandler.create(p.alloc, cap) catch {
        p.alloc.destroy(cap);
        self.releaseSnapStream();
        return false;
    };
    p.refs += 1;
    // Ours; the runtime takes its own. Releasing here frees it outright when
    // the call below fails before AddRef-ing, which is the point.
    defer handler.release();

    if (!web.capturePreview(.png, stream, @ptrCast(handler))) {
        log.warn("CapturePreview failed to start; viewer tile keeps its placeholder", .{});
        self.releaseSnapStream();
        // NOT `p.release()` here: the deferred `handler.release()` above frees
        // the handler outright (the call failed before any AddRef), and
        // `CallbackOwning`'s zero-hook gives the token reference back as it
        // goes. Releasing here too would decrement it twice.
        return false;
    }
    self.snap_in_flight_since_ms = now;
    self.snap_gen = gen;
    return true;
}

fn onCapturePreviewCompleted(cap: *SnapCapture, result: com.HRESULT) com.HRESULT {
    const self = cap.pending.pane orelse return com.S_OK;
    if (cap.gen != self.snap_gen) {
        // The late answer to a capture that went stale and was superseded
        // (T1423). Its stream is gone and the newer capture owns the guard.
        log.debug("hero snap late completion dropped kind=viewer", .{});
        return com.S_OK;
    }
    self.snap_in_flight_since_ms = null;
    // Not released when an opening card's retry (T2635) has already put the
    // NEXT capture's stream in its place.
    var asked_again = false;
    defer if (!asked_again) self.releaseSnapStream();

    if (com.failed(result)) {
        log.warn(
            "CapturePreview hr=0x{X:0>8}; viewer tile keeps its previous picture",
            .{@as(u32, @bitCast(result))},
        );
        return com.S_OK;
    }
    // Released while this capture was on its way (T3145): nothing reads the
    // picture, so it is not decoded, not installed and not published.
    if (self.takeReleasedLanding()) {
        log.debug("hero snap landed after release kind=viewer; dropped", .{});
        return com.S_OK;
    }
    const stream = self.snap_stream orelse return com.S_OK;
    // The same bytes at the same size are the picture the tile already shows
    // (T3050): a page sitting still answers an identical PNG every time, and
    // decoding it again on this thread buys nothing. Read before the rewind,
    // while the seek pointer still marks the end of what was written. An
    // opening card's capture (T2635) is always decoded: its fit is the check.
    const png_hash = snapStreamHash(stream, self.snap_w, self.snap_h);
    if (self.exact_want == null and self.snap_dib != null and
        sameSnap(self.snap_png_hash, png_hash))
    {
        self.snap_unchanged = true;
        log.debug("hero snap unchanged kind=viewer {}x{}; decode skipped", .{ self.snap_w, self.snap_h });
        return com.S_OK;
    }
    self.snap_unchanged = false;
    // The runtime leaves the seek pointer at the END, exactly as `respond`
    // documents for the resource-response stream. A decoder handed that reads
    // zero bytes and reports a corrupt image.
    if (!stream.rewind()) return com.S_OK;

    const thumb = gdiplus_decode.decodeScaled(@ptrCast(stream), self.snap_w, self.snap_h) orelse
        return com.S_OK;
    // An opening card (T2635) takes only the page laid out at its new size:
    // a capture of the old layout is dropped, the picture already held is
    // kept, and the page is asked again on its next paint.
    if (self.exact_want) |want| if (!exactFits(want.w, want.h, thumb.src_w, thumb.src_h)) {
        _ = w32.DeleteObject(thumb.dib);
        log.debug("viewer exact frame misfit pane={s} got={d}x{d} want={d}x{d} try={d}", .{
            self.paneId(), thumb.src_w, thumb.src_h, want.w, want.h, self.exact_tries,
        });
        if (self.exact_tries < exact_max_tries) {
            self.exact_tries += 1;
            // `startSnapCapture` releases this capture's stream and hangs
            // the next one's on the pane, which the deferred release must
            // then leave alone.
            asked_again = true;
            _ = self.startSnapCapture(std.time.milliTimestamp());
        }
        return com.S_OK;
    };
    if (self.exact_want != null) self.exact_landed = true;
    if (self.snap_dib) |old| _ = w32.DeleteObject(old);
    self.snap_png_hash = png_hash;
    self.snap_dib = thumb.dib;
    self.snap_dib_bits = thumb.bits;
    self.snap_dib_w = thumb.w;
    self.snap_dib_h = thumb.h;
    self.snap_dirty = true;
    log.debug("hero snap committed hwnd={?} kind=viewer {}x{}", .{ self.hwnd, thumb.w, thumb.h });

    // Same wake-up the renderer thread posts, so one path on the Window side
    // publishes and invalidates whichever kind of leaf produced the picture.
    if (self.hwnd) |h| _ = w32.PostMessageW(
        self.parent_window.hwnd orelse return com.S_OK,
        Window.WM_APP_HERO_SNAP,
        @intFromPtr(h),
        0,
    );
    return com.S_OK;
}

/// GUI thread, on `WM_APP_HERO_SNAP`: true when a newly decoded thumbnail is
/// waiting to be painted. The decode already happened on this thread, so
/// unlike a terminal's there is nothing left to copy — only the edge to report.
pub fn heroSnapPublish(self: *ViewerPane) bool {
    if (!self.snap_dirty) return false;
    self.snap_dirty = false;
    return true;
}

/// Hash of the PNG a capture wrote into `stream` (its bytes up to the seek
/// pointer, where the runtime leaves it) together with the size it is to be
/// decoded at (T3050). Null when the bytes cannot be read, which makes the
/// capture a changed one: the decode is the safe answer.
fn snapStreamHash(stream: *iface.IStream, w: i32, h: i32) ?u64 {
    const len = stream.position() orelse return null;
    if (len == 0 or len > std.math.maxInt(usize)) return null;
    var hglobal: ?*anyopaque = null;
    if (com.failed(w32.GetHGlobalFromStream(@ptrCast(stream), &hglobal))) return null;
    const hg = hglobal orelse return null;
    const mem = w32.GlobalLock(hg) orelse return null;
    defer _ = w32.GlobalUnlock(hg);
    return snapHash(mem[0..@intCast(len)], w, h);
}

/// The pure half of `snapStreamHash`: the encoded bytes and the decode size.
pub fn snapHash(png: []const u8, w: i32, h: i32) u64 {
    var hasher = std.hash.Wyhash.init(0);
    hasher.update(std.mem.asBytes(&w));
    hasher.update(std.mem.asBytes(&h));
    hasher.update(png);
    return hasher.final();
}

/// Whether a capture hashing to `new` is the picture hashed as `held`. An
/// unreadable capture (null) is never the same as anything (T3050).
pub fn sameSnap(held: ?u64, new: ?u64) bool {
    const a = held orelse return false;
    const b = new orelse return false;
    return a == b;
}

test "a hero capture is the held picture only for the same bytes at the same size (T3050)" {
    const png = "\x89PNG\r\n\x1a\nsame page";
    const held = snapHash(png, 320, 200);
    try std.testing.expect(sameSnap(held, snapHash(png, 320, 200)));
    // Same page decoded for a different tile size: a different picture.
    try std.testing.expect(!sameSnap(held, snapHash(png, 321, 200)));
    // A page that changed by one byte.
    try std.testing.expect(!sameSnap(held, snapHash("\x89PNG\r\n\x1a\nsame pagf", 320, 200)));
    // Nothing held, or an unreadable capture, is never "the same".
    try std.testing.expect(!sameSnap(null, held));
    try std.testing.expect(!sameSnap(held, null));
}

fn releaseSnapStream(self: *ViewerPane) void {
    if (self.snap_stream) |s| s.release();
    self.snap_stream = null;
}

/// True, once, when the capture that just landed was disowned by a
/// `releaseSnapshot` while it was in flight (T3145) and must be dropped.
fn takeReleasedLanding(self: *ViewerPane) bool {
    const pending = self.snap_release_pending;
    self.snap_release_pending = false;
    return pending;
}

/// Give back the decoded picture once nothing reads it (T3001): a fold's
/// pane-sized frame, a drag ghost's, or the hero tile after hero mode ends.
/// A capture still in flight cannot be called back, so it is marked
/// disowned (T3145) and dropped when it lands - unless something asks for a
/// frame again first. It used to be installed as it landed, and the picture
/// then sat in `snap_dib` until the next release or the pane closing.
pub fn releaseSnapshot(self: *ViewerPane) void {
    // The glass sheet's buffer is the same kind of thing: a pane-sized
    // picture nothing needs between paints of a pane nobody is looking at
    // (T3041). The next paint grows it back.
    self.releaseGlassBuf();
    // An opening card's ask (T2635) ends with the glide that made it.
    self.exact_want = null;
    self.exact_landed = false;
    if (self.snap_in_flight_since_ms != null) self.snap_release_pending = true;
    if (self.snap_dib) |dib| _ = w32.DeleteObject(dib);
    self.snap_png_hash = null;
    self.snap_unchanged = false;
    self.snap_dib = null;
    self.snap_dib_bits = null;
    self.snap_dib_w = 0;
    self.snap_dib_h = 0;
    self.snap_dirty = false;
}

test "T3145: a capture in flight when the snapshot is released is dropped when it lands, unless asked for again" {
    // Nothing in flight: a release frees the held picture and disowns nothing.
    var idle: ViewerPane = .{};
    idle.releaseSnapshot();
    try std.testing.expect(!idle.takeReleasedLanding());

    // In flight: the release still frees the picture held NOW, and the
    // capture on its way is disowned - dropped once, when it lands.
    var pane: ViewerPane = .{};
    const screen = w32.GetDC(null) orelse return error.SkipZigTest;
    const bmp = w32.CreateCompatibleBitmap(screen, 4, 4);
    _ = w32.ReleaseDC(null, screen);
    pane.snap_dib = @ptrCast(bmp orelse return error.SkipZigTest);
    pane.snap_dib_w = 4;
    pane.snap_dib_h = 4;
    pane.snap_in_flight_since_ms = std.time.milliTimestamp();
    pane.releaseSnapshot();
    try std.testing.expect(pane.snap_dib == null);
    try std.testing.expectEqual(@as(i32, 0), pane.snap_dib_w);
    // The bitmap is gone: deleting it again fails.
    try std.testing.expectEqual(@as(i32, 0), w32.DeleteObject(bmp.?));
    try std.testing.expect(pane.takeReleasedLanding());
    try std.testing.expect(!pane.takeReleasedLanding());

    // A glide taking the in-flight capture over wants its frame: kept.
    pane.releaseSnapshot();
    try std.testing.expect(pane.glideSnapRequest(800, 600));
    try std.testing.expect(!pane.takeReleasedLanding());

    // So does an opening card's exact ask (no controller here, so nothing
    // starts - but the disowning is undone the moment the frame is wanted).
    pane.releaseSnapshot();
    pane.page_rect = .{ .left = 0, .top = 0, .right = 800, .bottom = 600 };
    _ = pane.exactSnapRequest(800, 600);
    try std.testing.expect(!pane.takeReleasedLanding());

    // And the hero tile asking again - even when the schedule declines a new
    // capture because the disowned one is still on its way.
    pane.snap_in_flight_since_ms = std.time.milliTimestamp();
    pane.releaseSnapshot();
    const sched: hero_snap_schedule.Scheduler = .{};
    try std.testing.expect(!pane.heroSnapRequest(320, 200, &sched, std.time.milliTimestamp()));
    try std.testing.expect(!pane.takeReleasedLanding());
}

/// Drop this pane's thumbnail state. Called from `deinit`, and the reason the
/// stream is owned by the pane rather than by the in-flight handler.
fn deinitHeroSnap(self: *ViewerPane) void {
    self.releaseSnapStream();
    if (self.snap_dib) |dib| _ = w32.DeleteObject(dib);
    self.snap_dib = null;
    self.snap_dib_bits = null;
    self.snap_dib_w = 0;
    self.snap_dib_h = 0;
}

/// Match the controller's bounds to the host window's client area. Bounds are
/// physical pixels in the HOST window's client coordinates, which is why this
/// reads `GetClientRect` rather than taking the layout rect: the two agree
/// only when the host window has already been moved, and the layout pass moves
/// it first.
/// What the viewer bound syncs in the current layout pass cost (T2448): the
/// window resets it when a pass opens and reads it into the drag and glide
/// perf lines. Split into the parts a sync is made of, because a viewer in a
/// dragged row is resized on every pass and nothing had ever timed one.
pub const SyncCost = struct {
    count: u32 = 0,
    total_ns: u64 = 0,
    nav_ns: u64 = 0,
    bounds_ns: u64 = 0,
    toc_ns: u64 = 0,

    pub fn reset(self: *SyncCost) void {
        self.* = .{};
    }
};
pub var sync_cost: SyncCost = .{};

fn sinceNs(from: ?std.time.Instant) u64 {
    const s = from orelse return 0;
    const now = std.time.Instant.now() catch return 0;
    return now.since(s);
}

pub fn syncBounds(self: *ViewerPane) void {
    const h = self.hwnd orelse return;
    const t0 = std.time.Instant.now() catch null;
    defer {
        sync_cost.count +|= 1;
        sync_cost.total_ns +|= sinceNs(t0);
    }
    self.readScale();
    var r: w32.RECT = undefined;
    if (w32.GetClientRect(h, &r) == 0) return;
    const width = @max(r.right - r.left, 0);
    const height = @max(r.bottom - r.top, 0);

    // The bar reserves its band (Mac parity: the content is inset, never
    // covered), and follows the pane's width live.
    var top: i32 = 0;
    if (self.nav) |nav| {
        const tn = std.time.Instant.now() catch null;
        nav.place(width, self.scale);
        top = @min(
            nav_layout.Layout.init(self.scale, width, nav.shown()).bar_h,
            height,
        );
        sync_cost.nav_ns +|= sinceNs(tn);
    }

    if (self.controller) |c| {
        const tb = std.time.Instant.now() catch null;
        const page: w32.RECT = .{
            .left = 0,
            .top = top,
            .right = width,
            .bottom = height,
        };
        _ = c.setBounds(.{ .left = page.left, .top = page.top, .right = page.right, .bottom = page.bottom });
        self.ahead_rect = null;
        // A page that moved uncovers sheet the last paint skipped (T3041).
        if (self.page_rect == null or !std.meta.eql(self.page_rect.?, page)) self.glass_full_due = true;
        const moved = self.page_rect == null or self.page_rect.?.top != page.top or self.page_rect.?.left != page.left;
        self.page_rect = page;
        // A composition-hosted page is positioned by its visual, not by the
        // Bounds just set (T4151): the bar showing, hiding or rescaling moves
        // the page's origin, and the visual follows in its own commit.
        if (moved and self.comp_page_vis != null) self.placeCompPage();
        sync_cost.bounds_ns +|= sinceNs(tb);
    }

    // What the resize uncovered is painted now, in this pass (T2654).
    const old_w = self.synced_w;
    const old_h = self.synced_h;
    self.synced_w = width;
    self.synced_h = height;
    self.paintGrownStrips(h, old_w, old_h, width, height);

    // The find card follows the pane's width live too, and it is placed against
    // the CONTENT's top rather than the pane's — so a nav bar sliding in moves
    // the card down with the text instead of leaving it under the bar. A pane
    // dragged too narrow to hold a legible card hides it rather than shrinking
    // it past legibility; widening brings it straight back.
    if (self.find_open) {
        if (self.find_bar) |bar| {
            if (bar.place(top, width, self.scale)) bar.show() else bar.hide();
        }
    }

    // The TOC card follows the pane's width LIVE — dragging a split divider
    // across 720 DIP flips it between its gutter and overlay layouts here.
    if (self.pending) |p| {
        const tt = std.time.Instant.now() catch null;
        self.updateTOC(p.alloc);
        sync_cost.toc_ns +|= sinceNs(tt);
    }
}

/// Size the page ahead of a left or top edge grow (T4019): the page rect
/// `syncBounds` will ask for once this host is `width` x `height`, asked for
/// now, while the host is still its old size and clips it. Nothing else moves
/// and `page_rect` is left alone, so the `WM_SIZE` sync that follows paints
/// and flags exactly as before; its `put_Bounds` then repeats this one.
pub fn preSizePage(self: *ViewerPane, width: i32, height: i32) void {
    const c = self.controller orelse return;
    const h = self.hwnd orelse return;
    if (width <= 0 or height <= 0 or w32.IsWindowVisible(h) == 0) return;
    var top: i32 = 0;
    if (self.nav) |nav| top = @min(nav_layout.Layout.init(self.scale, width, nav.shown()).bar_h, height);
    if (self.page_rect) |cur| {
        // Only ever grows the page: a smaller one would uncover the host.
        if (width <= cur.right and height <= cur.bottom) return;
    }
    const want: w32.RECT = .{ .left = 0, .top = top, .right = width, .bottom = height };
    // Already asked for (the step a prediction guessed right): asking again
    // would only make the browser lay the same size out twice.
    if (self.ahead_rect) |a| if (std.meta.eql(a, want)) return;
    _ = c.setBounds(.{ .left = want.left, .top = want.top, .right = want.right, .bottom = want.bottom });
    self.ahead_rect = want;
}

/// Put a page sized ahead (`preSizePage`, T4019) back to exactly its host:
/// a drag that stopped, or took a step the prediction did not, would
/// otherwise leave the page's right or bottom edge - its scrollbar - clipped.
/// It re-runs the exact sync against the host as it is now, rather than
/// restoring `page_rect`, which a held sync (T2838) may not have caught up.
pub fn dropPageAhead(self: *ViewerPane) void {
    if (self.ahead_rect == null) return;
    self.syncBounds();
}

/// The bounds sync a live layout batch held (T2838), run by the window once
/// the batch has landed and the terminals' renderers are awake.
pub fn syncBoundsLive(self: *ViewerPane) void {
    const was = self.live_layout;
    self.live_layout = true;
    defer self.live_layout = was;
    Window.traceRenderStage("viewer-held-sync", self.hwnd);
    const before = sync_cost;
    self.syncBounds();
    // T2946: this one sync's parts, so a heavy glide tick's viewer share names
    // which of the bar, the web view's bounds and the contents card it was.
    if (Window.stackTraceOn()) Window.stackTrace("stack trace viewer sync total_us={d} nav_us={d} bounds_us={d} toc_us={d}", .{
        (sync_cost.total_ns -| before.total_ns) / 1000,
        (sync_cost.nav_ns -| before.nav_ns) / 1000,
        (sync_cost.bounds_ns -| before.bounds_ns) / 1000,
        (sync_cost.toc_ns -| before.toc_ns) / 1000,
    });
}

/// Pay the parent-position refresh a move inside the size loop owed. The
/// window calls this at `WM_EXITSIZEMOVE`.
pub fn settleMove(self: *ViewerPane) void {
    self.in_size_loop = false;
    // A page sized ahead of a step that never came (T4019) is put back.
    self.dropPageAhead();
    // The nav bar the drag hid comes back now (T2767), not a beat later.
    if (self.nav) |nav| nav.settle();
    if (!self.move_owed) return;
    self.move_owed = false;
    if (self.controller) |c| c.notifyParentWindowPositionChanged();
}

/// What the viewers' own `WM_SIZE` and `WM_MOVE` handlers cost (T2866), in QPC
/// ticks, while `Window.batchCostOn()`: the per-pane move trace takes it out
/// of the move it ran inside, so a slow viewer move says whether it was the
/// OS or the bounds sync / parent-position refresh. UI thread only.
pub var handler_cost: struct { size_qpc: i64 = 0, move_qpc: i64 = 0 } = .{};

fn qpcSince(t0: i64) i64 {
    var t1: i64 = 0;
    _ = w32.QueryPerformanceCounter(&t1);
    return t1 - t0;
}

// -------------------------------------------------------------------------
// The creation chain
// -------------------------------------------------------------------------

/// The token both async hops carry instead of the pane pointer.
///
/// Two references: one the pane holds for its whole life, one the outstanding
/// hop holds. The hop's reference moves from the environment waiter to the
/// controller handler without ever being dropped in between, so there is
/// exactly one place a hop can lose track of it — and it is the same place the
/// hop ends.
pub const Pending = struct {
    pane: ?*ViewerPane,
    refs: u8,
    alloc: Allocator,

    fn release(self: *Pending) void {
        std.debug.assert(self.refs > 0);
        self.refs -= 1;
        if (self.refs == 0) self.alloc.destroy(self);
    }
};

/// `ICoreWebView2CreateCoreWebView2ControllerCompletedHandler` — a COM object
/// we implement, on `com.Callback`'s one vtable (T376).
const ControllerCompletedHandler = com.Callback(
    iface.IID_ControllerCompletedHandler,
    onControllerCompleted,
);

const DeferredStart = struct {
    alloc: Allocator,
    host: *webview2.Host,
};

/// `start`, held until somebody can see the pane (T3036, PA-V04). The chrome
/// (nav bar and its helpers) is built now, so a pane that is shown keeps the
/// layout it always had; only the renderer process and the page load wait.
/// A pane still visible one message-loop hop from now starts then; a pane
/// hidden by then - every restored background tab - starts on its first
/// `setVisible(true)`, and one that is never shown never starts at all.
pub fn startWhenShown(self: *ViewerPane, alloc: Allocator, host: *webview2.Host) void {
    std.debug.assert(self.state == .idle);
    const hwnd = self.hwnd orelse {
        // `start` asserts a host window; keep the same contract loud.
        std.debug.assert(false);
        return;
    };
    self.ensureNav(alloc, self.hinstance, hwnd);
    self.deferred_start = .{ .alloc = alloc, .host = host };
    // A post that cannot be queued must not strand the pane: start now, as
    // before this change.
    if (w32.PostMessageW(hwnd, WM_APP_VIEWER_START, 0, 0) == 0) _ = self.payDeferredStart();
}

/// Whether this pane's web view is still owed a `start` (T3036).
pub fn startDeferred(self: *const ViewerPane) bool {
    return self.deferred_start != null;
}

/// Run the `start` that `startWhenShown` held, once.
/// True when this call started the web view (its first load is then still to
/// come, and reads the file as it stands).
pub fn payDeferredStart(self: *ViewerPane) bool {
    const d = self.deferred_start orelse return false;
    self.deferred_start = null;
    if (self.state != .idle or self.hwnd == null) return false;
    log.debug("viewer pane {s}: starting web view", .{self.paneId()});
    self.start(d.alloc, d.host);
    return true;
}

/// Begin creating this pane's web view on the app's shared environment.
///
/// Safe to call only once (the state guard asserts it): a second chain would
/// leave two tokens holding the pane. Failures are not exceptional — a box
/// without WebView2 lands in `.failed` with an error card, and that is a
/// supported machine.
pub fn start(self: *ViewerPane, alloc: Allocator, host: *webview2.Host) void {
    std.debug.assert(self.state == .idle);
    std.debug.assert(self.hwnd != null);

    const p = alloc.create(Pending) catch {
        self.fail(.environment_unavailable);
        return;
    };
    p.* = .{ .pane = self, .refs = 2, .alloc = alloc };
    self.pending = p;
    self.state = .waiting_env;
    self.webview_host = host;

    // The other half of `createHostWindow`'s ensureNav — whichever call runs
    // second creates the bar (T159).
    if (self.hwnd) |h| self.ensureNav(alloc, self.hinstance, h);

    // Resolved here rather than per request: the resource handler runs dozens
    // of times for one page. The walk itself (from the exe outward) happens
    // once per process — the host caches it for every pane (T3055) — and the
    // pane keeps its own copy because tests point it elsewhere. A null result
    // is not fatal — the pane still comes up, and its template request 404s
    // with a log line naming the cause.
    if (self.resources_dir == null) {
        if (host.viewerAssetsDir(resolveViewerAssets)) |dir| {
            self.resources_dir = alloc.dupe(u8, dir) catch null;
        }
        if (self.resources_dir == null) log.warn(
            "no bundled viewer assets found; file viewers will not render",
            .{},
        );
    }

    // May answer synchronously when the environment is already up or already
    // known to be unavailable, which is why `pending`/`state` are set first.
    host.request(.{ .ctx = p, .func = onEnvironmentReady });
}

/// The walk `Host.viewerAssetsDir` caches: the app resources directory plus
/// `viewer`, or null when this installation has none.
fn resolveViewerAssets(alloc: Allocator) ?[]u8 {
    var dirs = internal_os.resourcesDir(alloc) catch return null;
    defer dirs.deinit(alloc);
    const dir = dirs.app() orelse return null;
    return std.fs.path.join(alloc, &.{ dir, "viewer" }) catch null;
}

fn onEnvironmentReady(ctx: *anyopaque, result: webview2.Host.Result) void {
    const p: *Pending = @ptrCast(@alignCast(ctx));
    const self = p.pane orelse {
        // The pane was closed while the environment was still coming up.
        p.release();
        return;
    };

    switch (result) {
        .failed => |f| {
            self.fail(f);
            p.release();
        },
        .ready => |env| {
            const hwnd = self.hwnd orelse {
                self.fail(.environment_unavailable);
                p.release();
                return;
            };
            // Kept for the pane's life: `CreateWebResourceResponse` lives on
            // the environment, and the resource handler needs one per request.
            // The Host's reference is the Host's; this is ours.
            if (self.env == null) {
                env.addRef();
                self.env = env;
                if (self.webview_host) |h| self.env_generation = h.generation;
            }
            // T4077: the page as a visual in the window's tree, when asked
            // for and possible; anything short of that is the HWND page.
            if (self.startCompController(p, env, hwnd)) return;
            // startHwndController takes its own hop reference.
            defer p.release();
            self.startHwndController(p);
        },
    }
}

fn onControllerCompleted(
    p: *Pending,
    result: com.HRESULT,
    controller: ?*iface.ICoreWebView2Controller,
) com.HRESULT {
    // Runs on the GUI thread, off its message loop. Keep it short.
    const self = p.pane orelse {
        // The pane went away mid-creation. The controller still has to be
        // closed, or a renderer process outlives the pane that asked for it.
        if (controller) |c| {
            c.close();
        }
        p.release();
        return com.S_OK;
    };
    defer p.release();

    if (com.failed(result) or controller == null) {
        log.warn("controller creation failed hr=0x{X:0>8} controller={s}", .{
            @as(u32, @bitCast(result)),
            if (controller == null) "null" else "set",
        });
        self.fail(.create_callback_failed);
        return com.S_OK;
    }

    // Borrowed for the duration of Invoke; we are keeping it.
    controller.?.addRef();
    self.adoptController(controller.?);
    return com.S_OK;
}

/// `ICoreWebView2CreateCoreWebView2CompositionControllerCompletedHandler`
/// (T4077), on the same one vtable.
const CompControllerCompletedHandler = com.Callback(
    iface.IID_CompositionControllerCompletedHandler,
    onCompControllerCompleted,
);

/// Ask for the web view as a composition-hosted controller (T4077) when
/// `GHOZTTY_VIEWER_COMP` is on and the window has a composition tree to hang
/// the page in. False when the HWND page should be made instead; the hop's
/// reference on `p` is then still the caller's.
fn startCompController(self: *ViewerPane, p: *Pending, env: *iface.ICoreWebView2Environment, hwnd: w32.HWND) bool {
    const knob = viewer_comp.enabled();
    if (!knob) {
        self.hosting = .window_knob_off;
        log.info("viewer pane {s}: {s} opts this viewer out; the page is a child window (T4081)", .{ self.paneId(), viewer_comp.env_knob });
        return false;
    }
    // T4092 (D112): a screen reader reads nothing of a composition-hosted
    // page on today's runtimes, so while one is running the page is made as
    // a child window. Asked per pane, at creation - and again when a screen
    // reader starts or stops (`recheckHosting`, T4099).
    const hosting = currentHosting(knob);
    self.hosting = hosting;
    if (!hosting.composed()) {
        log.info("viewer pane {s}: a screen reader is running; the page is a child window so it stays readable (T4092)", .{self.paneId()});
        return false;
    }
    log.debug("viewer pane {s}: hosting={s} screen_reader=false uia_clients={}", .{ self.paneId(), @tagName(hosting), viewer_uia_host.uiaClientsListening() });
    // A bare test pane has no window, so no tree.
    if (self.pane_view == null) return false;
    // Capability only: a hidden page never joins the visible one's tree (T4633).
    const win = viewer_reveal_wait.hostWindow(self.parent_window);
    if (win.chrome_host == null) {
        log.info("viewer pane {s}: no composition host on this window; the page is a child window", .{self.paneId()});
        return false;
    }
    const env3 = env.queryV3() orelse {
        log.info("viewer pane {s}: runtime has no ICoreWebView2Environment3; the page is a child window", .{self.paneId()});
        return false;
    };
    defer env3.release();
    const handler = CompControllerCompletedHandler.create(p.alloc, p) catch return false;
    defer handler.release();
    self.state = .creating;
    const hr = env3.createCompositionController(hwnd, @ptrCast(handler));
    if (com.failed(hr)) {
        log.warn("CreateCoreWebView2CompositionController hr=0x{X:0>8}; the page is a child window", .{@as(u32, @bitCast(hr))});
        return false;
    }
    log.info("viewer pane {s}: web view creating in the window's composition tree (T4077)", .{self.paneId()});
    return true;
}

pub fn onCompControllerCompleted(p: *Pending, result: com.HRESULT, cc: ?*iface.ICoreWebView2CompositionController) com.HRESULT {
    // T4665's test seam: held, this runs again later with the same arguments.
    if (viewer_controller_hold.take(p, result, cc)) return com.S_OK;
    const self = p.pane orelse {
        // The pane went away mid-creation: close what was made.
        if (cc) |c| if (c.queryController()) |ctl| {
            ctl.close();
            ctl.release();
        };
        p.release();
        return com.S_OK;
    };
    defer p.release();
    const c = cc orelse {
        log.warn("composition controller creation failed hr=0x{X:0>8}; the page is a child window", .{@as(u32, @bitCast(result))});
        self.startHwndController(p);
        return com.S_OK;
    };
    if (com.failed(result)) {
        log.warn("composition controller creation failed hr=0x{X:0>8}; the page is a child window", .{@as(u32, @bitCast(result))});
        self.startHwndController(p);
        return com.S_OK;
    }
    const ctl = c.queryController() orelse {
        log.warn("composition controller answers no ICoreWebView2Controller; the page is a child window", .{});
        self.startHwndController(p);
        return com.S_OK;
    };
    // Borrowed for the duration of Invoke; we are keeping it.
    c.addRef();
    self.comp_controller = c;
    // Parked, or closed and waiting for its undo (T4665): navigate now, but
    // leave the visual to the switch's held unpark. If the switch won the
    // race there is a host, and its reveal waits for this attach.
    if (self.parent_window.hwnd == null) {
        self.comp_parked = true;
    } else if (!self.attachCompPage()) {
        ctl.close();
        ctl.release();
        c.release();
        self.comp_controller = null;
        self.startHwndController(p);
        return com.S_OK;
    }
    self.adoptController(ctl);
    // `adoptController` placed the bounds; the container follows them.
    self.placeCompPage();
    self.wireCompInput(p);
    return com.S_OK;
}

/// `ICoreWebView2CursorChangedEventHandler` (T4079): `Invoke(sender, args)`.
const CompCursorChangedHandler = com.CallbackOwning(
    iface.IID_CursorChangedHandler,
    onCompCursorChanged,
    releasePendingToken,
);

fn onCompCursorChanged(p: *Pending, sender: ?*anyopaque, args: ?*anyopaque) com.HRESULT {
    _ = sender;
    _ = args;
    const self = p.pane orelse return com.S_OK;
    const hwnd = self.hwnd orelse return com.S_OK;
    // Only while the mouse is over this host: WM_SETCURSOR owns it otherwise.
    var pt: w32.POINT = undefined;
    const over = w32.GetCursorPos_(&pt) != 0 and w32.WindowFromPoint(pt) == hwnd;
    const shown = over and self.applyCompCursor(hwnd);
    log.debug("viewer pane {s}: page cursor changed (shown={}) (T4079)", .{ self.paneId(), shown });
    return com.S_OK;
}

/// The input a composition-hosted page gets from no window of its own
/// beyond the mouse (T4079): the page's own cursor changes, and OLE drag and
/// drop. Touch and pen are forwarded straight from the host's WM_POINTER
/// messages (`forwardCompPointer`). Each piece that cannot be had is logged
/// and the page keeps the rest.
fn wireCompInput(self: *ViewerPane, p: *Pending) void {
    const c = self.comp_controller orelse return;
    if (self.comp_cursor_handler == null) cursor: {
        const handler = CompCursorChangedHandler.create(p.alloc, p) catch break :cursor;
        p.refs += 1;
        if (!c.addCursorChanged(@ptrCast(handler))) {
            log.warn("viewer pane {s}: add_CursorChanged failed; the page's cursor follows the mouse only", .{self.paneId()});
            handler.release();
            break :cursor;
        }
        self.comp_cursor_handler = handler;
    }
    if (self.comp_drop == null) self.registerCompDrop();
}

/// The host window's drop target for the page (T4079). The window-hosted
/// web view registers one on its own child window; here there is none, so
/// without this a drag over the page - from Explorer, or from the page
/// itself - finds nowhere to land.
fn registerCompDrop(self: *ViewerPane) void {
    const c = self.comp_controller orelse return;
    const hwnd = self.hwnd orelse return;
    const v3 = c.queryV3() orelse {
        log.warn("viewer pane {s}: runtime has no ICoreWebView2CompositionController3; no drag and drop on the page", .{self.paneId()});
        return;
    };
    // RegisterDragDrop wants OLE, not just COM, on this thread.
    if (!ole_ready) {
        const hr = w32.OleInitialize(null);
        ole_ready = !com.failed(hr);
        if (!ole_ready) log.warn("OleInitialize hr=0x{X:0>8}", .{@as(u32, @bitCast(hr))});
    }
    const target = CompDropTarget.create(self) orelse {
        v3.release();
        return;
    };
    const hr = w32.RegisterDragDrop(hwnd, @ptrCast(target));
    if (com.failed(hr)) {
        log.warn("viewer pane {s}: RegisterDragDrop hr=0x{X:0>8}; no drag and drop on the page", .{ self.paneId(), @as(u32, @bitCast(hr)) });
        target.pane = null;
        target.release();
        v3.release();
        return;
    }
    self.comp_v3 = v3;
    self.comp_drop = target;
    log.info("viewer pane {s}: drop target registered for the composition-hosted page (T4079)", .{self.paneId()});
}

threadlocal var ole_ready: bool = false;

/// `WM_GETOBJECT(UiaRootObjectId)` on the host of a composition-hosted page
/// (T4080): the host's own root provider, whose `IRawElementProviderHwndOverride`
/// hands UIA the page's provider for Chromium's input window under the host
/// (`viewer_uia_host.zig` says why it is not the page's provider itself, and
/// why the provider is fetched here, on the UI thread, and parked in the
/// GIT). Null (DefWindowProc answers) on the child-window path, or when the
/// page's provider cannot be had: the page is then absent to a screen
/// reader, the state before this.
fn compUiaRoot(self: *ViewerPane, hwnd: w32.HWND, wparam: usize, lparam: isize) ?isize {
    const c = self.comp_controller orelse return null;
    if (self.comp_uia_host == null) {
        if (self.comp_uia_warned) return null;
        const cookie = registerCompUiaPage(self, c) orelse {
            self.comp_uia_warned = true;
            return null;
        };
        var id: [36]u8 = undefined;
        @memcpy(&id, self.paneId()[0..36]);
        self.comp_uia_host = viewer_uia_host.Host.create(self.parent_window.app.core_app.alloc, hwnd, cookie, id) catch return null;
        log.info("viewer pane {s}: UI Automation root is the host's override provider (T4080)", .{self.paneId()});
    }
    return strip_uia_provider.UiaReturnRawElementProvider(hwnd, wparam, lparam, self.comp_uia_host.?.simplePtr());
}

/// The page's UIA provider, fetched on this (the UI) thread and registered
/// in the GIT for UIA's worker thread. Its cookie, or null (logged).
fn registerCompUiaPage(self: *ViewerPane, c: *iface.ICoreWebView2CompositionController) ?u32 {
    const v2 = c.queryV2() orelse {
        log.warn("viewer pane {s}: runtime has no ICoreWebView2CompositionController2; the page is not reachable by UI Automation", .{self.paneId()});
        return null;
    };
    defer v2.release();
    const unk = v2.automationProvider() orelse {
        log.warn("viewer pane {s}: get_AutomationProvider gave nothing; the page is not reachable by UI Automation", .{self.paneId()});
        return null;
    };
    defer unk.release();
    const simple = unk.query(&viewer_uia_host.IID_IRawElementProviderSimple) orelse {
        log.warn("viewer pane {s}: the page's automation provider is no IRawElementProviderSimple; the page is not reachable by UI Automation", .{self.paneId()});
        return null;
    };
    defer simple.release();
    return viewer_uia_host.registerPage(@ptrCast(simple));
}

/// A screen point (OLE's `POINTL`) as a page point, for the drag forwards.
fn compDropPoint(self: *ViewerPane, x: i32, y: i32) iface.POINT {
    var pt: w32.POINT = .{ .x = x, .y = y };
    if (self.hwnd) |h| _ = w32.ScreenToClient(h, &pt);
    const page = self.page_rect orelse return .{ .x = pt.x, .y = pt.y };
    return .{ .x = pt.x - page.left, .y = pt.y - page.top };
}

/// `IDropTarget` on the viewer's host window (T4079), forwarding to the
/// page. Its own reference count: OLE holds one while it is registered and
/// another across a drag in progress, so it can outlive the pane, which
/// nulls `pane` when it goes and every call after that refuses the drop.
const CompDropTarget = extern struct {
    vtable: *const Vtbl,
    refs: u32,
    pane: ?*ViewerPane,

    // {00000122-0000-0000-C000-000000000046}
    const IID_IDropTarget: com.GUID = .{
        .Data1 = 0x00000122,
        .Data2 = 0x0000,
        .Data3 = 0x0000,
        .Data4 = .{ 0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46 },
    };

    /// OLE's `POINTL`, by value.
    const POINTL = extern struct { x: i32, y: i32 };

    const Vtbl = extern struct {
        QueryInterface: *const fn (*CompDropTarget, *const com.GUID, *?*anyopaque) callconv(.winapi) com.HRESULT,
        AddRef: *const fn (*CompDropTarget) callconv(.winapi) u32,
        Release: *const fn (*CompDropTarget) callconv(.winapi) u32,
        DragEnter: *const fn (*CompDropTarget, ?*anyopaque, u32, POINTL, *u32) callconv(.winapi) com.HRESULT,
        DragOver: *const fn (*CompDropTarget, u32, POINTL, *u32) callconv(.winapi) com.HRESULT,
        DragLeave: *const fn (*CompDropTarget) callconv(.winapi) com.HRESULT,
        Drop: *const fn (*CompDropTarget, ?*anyopaque, u32, POINTL, *u32) callconv(.winapi) com.HRESULT,
    };

    const vtable_impl: Vtbl = .{
        .QueryInterface = queryInterface,
        .AddRef = addRefCom,
        .Release = releaseCom,
        .DragEnter = dragEnter,
        .DragOver = dragOver,
        .DragLeave = dragLeave,
        .Drop = dropCom,
    };

    fn create(pane: *ViewerPane) ?*CompDropTarget {
        const self = std.heap.page_allocator.create(CompDropTarget) catch return null;
        self.* = .{ .vtable = &vtable_impl, .refs = 1, .pane = pane };
        return self;
    }

    fn release(self: *CompDropTarget) void {
        _ = releaseCom(self);
    }

    fn queryInterface(self: *CompDropTarget, riid: *const com.GUID, out: *?*anyopaque) callconv(.winapi) com.HRESULT {
        if (com.guidEql(riid, &com.IID_IUnknown) or com.guidEql(riid, &IID_IDropTarget)) {
            _ = addRefCom(self);
            out.* = self;
            return com.S_OK;
        }
        out.* = null;
        return com.E_NOINTERFACE;
    }

    fn addRefCom(self: *CompDropTarget) callconv(.winapi) u32 {
        return @atomicRmw(u32, &self.refs, .Add, 1, .monotonic) + 1;
    }

    fn releaseCom(self: *CompDropTarget) callconv(.winapi) u32 {
        const left = @atomicRmw(u32, &self.refs, .Sub, 1, .acq_rel) - 1;
        if (left == 0) std.heap.page_allocator.destroy(self);
        return left;
    }

    fn page(self: *CompDropTarget) ?struct { *ViewerPane, *iface.ICoreWebView2CompositionController3 } {
        const pane = self.pane orelse return null;
        const v3 = pane.comp_v3 orelse return null;
        return .{ pane, v3 };
    }

    fn dragEnter(self: *CompDropTarget, data: ?*anyopaque, keys: u32, pt: POINTL, effect: *u32) callconv(.winapi) com.HRESULT {
        const pv = self.page() orelse {
            effect.* = viewer_comp.drop_effect_none;
            return com.S_OK;
        };
        const d = data orelse {
            effect.* = viewer_comp.drop_effect_none;
            return com.S_OK;
        };
        const hr = pv[1].dragEnter(d, keys, pv[0].compDropPoint(pt.x, pt.y), effect);
        log.info("viewer pane {s}: drag entered the page hr=0x{X:0>8} effect={d} (T4079)", .{ pv[0].paneId(), @as(u32, @bitCast(hr)), effect.* });
        return hr;
    }

    fn dragOver(self: *CompDropTarget, keys: u32, pt: POINTL, effect: *u32) callconv(.winapi) com.HRESULT {
        const pv = self.page() orelse {
            effect.* = viewer_comp.drop_effect_none;
            return com.S_OK;
        };
        return pv[1].dragOver(keys, pv[0].compDropPoint(pt.x, pt.y), effect);
    }

    fn dragLeave(self: *CompDropTarget) callconv(.winapi) com.HRESULT {
        const pv = self.page() orelse return com.S_OK;
        return pv[1].dragLeave();
    }

    fn dropCom(self: *CompDropTarget, data: ?*anyopaque, keys: u32, pt: POINTL, effect: *u32) callconv(.winapi) com.HRESULT {
        const pv = self.page() orelse {
            effect.* = viewer_comp.drop_effect_none;
            return com.S_OK;
        };
        const d = data orelse {
            effect.* = viewer_comp.drop_effect_none;
            return com.S_OK;
        };
        const hr = pv[1].drop(d, keys, pv[0].compDropPoint(pt.x, pt.y), effect);
        log.info("viewer pane {s}: drop on the page hr=0x{X:0>8} effect={d} (T4079)", .{ pv[0].paneId(), @as(u32, @bitCast(hr)), effect.* });
        return hr;
    }
};

/// Forward a host-window touch or pen pointer message to a
/// composition-hosted page (T4079), the way `forwardCompMouse` forwards the
/// mouse. True when it went to the page; a mouse pointer, or one the page
/// does not own, goes on to `DefWindowProc`, which makes the ordinary mouse
/// messages of it.
fn forwardCompPointer(self: *ViewerPane, hwnd: w32.HWND, msg: u32, wparam: usize) bool {
    const c = self.comp_controller orelse return false;
    const page = self.page_rect orelse return false;
    const kind = iface.PointerEventKind.fromMessage(msg) orelse return false;
    const id: u32 = @truncate(wparam & 0xFFFF);
    var ptype: u32 = 0;
    if (w32.GetPointerType(id, &ptype) == 0) return false;
    if (ptype != w32.PT_TOUCH and ptype != w32.PT_PEN) return false;
    var touch: w32.POINTER_TOUCH_INFO = undefined;
    var pen: w32.POINTER_PEN_INFO = undefined;
    const pi: *const w32.POINTER_INFO = if (ptype == w32.PT_TOUCH) blk: {
        if (w32.GetPointerTouchInfo(id, &touch) == 0) return false;
        break :blk &touch.pointerInfo;
    } else blk: {
        if (w32.GetPointerPenInfo(id, &pen) == 0) return false;
        break :blk &pen.pointerInfo;
    };
    var origin: w32.POINT = .{ .x = 0, .y = 0 };
    _ = w32.ClientToScreen(hwnd, &origin);
    const held = if (self.comp_pointer) |p| p == id else false;
    const at = viewer_comp.pointerPoint(
        .{ .left = page.left, .top = page.top, .right = page.right, .bottom = page.bottom },
        .{ .x = pi.ptPixelLocation.x - origin.x, .y = pi.ptPixelLocation.y - origin.y },
        msg,
        held,
    ) orelse return false;
    // The page's origin on screen: every location below is made relative to it.
    const dx = origin.x + page.left;
    const dy = origin.y + page.top;

    const env = self.env orelse return false;
    const env3 = env.queryV3() orelse return false;
    defer env3.release();
    const info = env3.createPointerInfo() orelse return false;
    defer info.release();
    const v = info.vtable;
    _ = v.put_PointerKind(info, ptype);
    _ = v.put_PointerId(info, pi.pointerId);
    _ = v.put_FrameId(info, pi.frameId);
    _ = v.put_PointerFlags(info, pi.pointerFlags);
    var dev: w32.RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
    var disp: w32.RECT = dev;
    if (w32.GetPointerDeviceRects(pi.sourceDevice, &dev, &disp) != 0) {
        _ = v.put_PointerDeviceRect(info, ifaceRect(dev));
        _ = v.put_DisplayRect(info, ifaceRect(disp));
    }
    const raw: viewer_comp.Point = .{ .x = pi.ptPixelLocationRaw.x - dx, .y = pi.ptPixelLocationRaw.y - dy };
    const vdisp = compRect(disp);
    const vdev = compRect(dev);
    const him = viewer_comp.himetric(at, vdisp, vdev);
    const him_raw = viewer_comp.himetric(raw, vdisp, vdev);
    _ = v.put_PixelLocation(info, .{ .x = at.x, .y = at.y });
    _ = v.put_PixelLocationRaw(info, .{ .x = raw.x, .y = raw.y });
    _ = v.put_HimetricLocation(info, .{ .x = him.x, .y = him.y });
    _ = v.put_HimetricLocationRaw(info, .{ .x = him_raw.x, .y = him_raw.y });
    _ = v.put_Time(info, pi.dwTime);
    _ = v.put_HistoryCount(info, pi.historyCount);
    _ = v.put_InputData(info, pi.InputData);
    _ = v.put_KeyStates(info, pi.dwKeyStates);
    _ = v.put_PerformanceCount(info, pi.PerformanceCount);
    _ = v.put_ButtonChangeKind(info, pi.ButtonChangeType);
    if (ptype == w32.PT_PEN) {
        _ = v.put_PenFlags(info, pen.penFlags);
        _ = v.put_PenMask(info, pen.penMask);
        _ = v.put_PenPressure(info, pen.pressure);
        _ = v.put_PenRotation(info, pen.rotation);
        _ = v.put_PenTiltX(info, pen.tiltX);
        _ = v.put_PenTiltY(info, pen.tiltY);
    } else {
        _ = v.put_TouchFlags(info, touch.touchFlags);
        _ = v.put_TouchMask(info, touch.touchMask);
        _ = v.put_TouchContact(info, ifaceRect(viewer_comp.toPage(compRect(touch.rcContact), dx, dy)));
        _ = v.put_TouchContactRaw(info, ifaceRect(viewer_comp.toPage(compRect(touch.rcContactRaw), dx, dy)));
        _ = v.put_TouchOrientation(info, touch.orientation);
        _ = v.put_TouchPressure(info, touch.pressure);
    }
    switch (kind) {
        .down => self.comp_pointer = id,
        .up, .leave => if (held) {
            self.comp_pointer = null;
        },
        else => {},
    }
    if (!c.sendPointerInput(kind, info)) {
        log.debug("viewer pane {s}: SendPointerInput refused kind={s}", .{ self.paneId(), @tagName(kind) });
    }
    return true;
}

fn compRect(r: anytype) viewer_comp.Rect {
    return .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
}

fn ifaceRect(r: anytype) iface.RECT {
    return .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
}

/// The HWND page after the composition route could not be had (T4077): one
/// more hop on `p`, exactly as `onEnvironmentReady` makes it.
fn startHwndController(self: *ViewerPane, p: *Pending) void {
    const env = self.env orelse return self.fail(.environment_unavailable);
    const hwnd = self.hwnd orelse return self.fail(.environment_unavailable);
    const handler = ControllerCompletedHandler.create(p.alloc, p) catch return self.fail(.environment_unavailable);
    defer handler.release();
    p.refs += 1;
    self.state = .creating;
    const hr = env.createController(hwnd, @ptrCast(handler));
    if (com.failed(hr)) {
        log.warn("CreateCoreWebView2Controller hr=0x{X:0>8}", .{@as(u32, @bitCast(hr))});
        self.fail(.create_call_failed);
        p.release();
    }
}

/// Hang the page in the window's pane layer (T4077): a container from the
/// host, and the web view pointed at it. False, with the reason logged, when
/// either step fails - the open question this spike answers first is
/// whether `put_RootVisualTarget` takes a visual from the host's
/// `DCompositionCreateDevice` device.
fn attachCompPage(self: *ViewerPane) bool {
    const c = self.comp_controller orelse return false;
    const h = if (self.parent_window.chrome_host) |*h| h else return false;
    const vis = h.viewerAdopt() catch |err| {
        const f = chrome_comp.Host.lastFailure();
        log.warn("viewer page container failed ({}) at {s}: hr=0x{x:0>8}", .{ err, f.stage, chrome_comp.hex(f.hr) });
        return false;
    };
    // The web view hangs from a visual of its own inside the container, put
    // at the Bounds' origin by `placeCompPage` (T4151).
    const page_vis = h.viewerPageVisual(vis) catch |err| {
        const f = chrome_comp.Host.lastFailure();
        log.warn("viewer page visual failed ({}) at {s}: hr=0x{x:0>8}", .{ err, f.stage, chrome_comp.hex(f.hr) });
        h.paneDrop(vis);
        return false;
    };
    const hr = c.setRootVisualTarget(page_vis);
    if (com.failed(hr)) {
        log.warn("put_RootVisualTarget hr=0x{X:0>8}; the page is a child window", .{@as(u32, @bitCast(hr))});
        chrome_comp.Host.releaseRef(page_vis);
        h.paneDrop(vis);
        return false;
    }
    self.comp_visual = vis;
    self.comp_page_vis = page_vis;
    self.comp_page_at = null;
    self.comp_epoch = h.epoch;
    handoff_profile.count(.attaches);
    // The band was painted before there was a page to hang over (T4078):
    // its next paint puts it up as a visual in front of this container.
    if (self.nav) |n| _ = w32.InvalidateRect(n.hwnd, null, 0);
    log.info("viewer pane {s}: page hosted in the window's composition tree (T4077, host rebuilds={d} epoch={d})", .{ self.paneId(), h.rebuilds, h.epoch });
    return true;
}

/// Give the page's visuals back to the host that made them (T4425), as the
/// workspace parks and before a surrender tears that host down. DComp frees a
/// released visual only at its device's next commit, and the host's teardown
/// commit is the last that device gets: a container still held past it - and
/// `placeCompPage` lets go of it only on the next adopt - kept the old host's
/// whole device alive, about 12 MB a workspace switch.
pub fn parkCompPage(self: *ViewerPane) void {
    const vis = self.comp_visual orelse return;
    const h = if (self.parent_window.chrome_host) |*h| h else return;
    if (h.epoch != self.comp_epoch) return;
    // Held in the leaving layer, it lets go when the fade ends (T4624).
    if (self.comp_fading) return;
    if (self.comp_controller) |c| _ = c.setRootVisualTarget(null);
    self.comp_visual = null;
    commit_coherence.forget(@intFromPtr(vis));
    self.dropCompPageVis();
    self.dropCompRound();
    self.band.drop(h);
    self.cards.drop(h);
    h.bandDrop(&self.toc_slide);
    h.paneDrop(vis);
    self.comp_parked = true;
}

/// The other half of `parkCompPage`: the page hangs in the adopting host.
pub fn unparkCompPage(self: *ViewerPane) void {
    viewer_fade_park.release(self);
    if (!self.comp_parked) return;
    // This can be the very first bind. Give it the same HWND fallback as
    // creation, but retire the already-subscribed controller first.
    if (!self.attachCompPage()) return self.rebuildController(null);
    self.comp_parked = false;
    self.placeCompPage();
}

var page_gdiflush_state: ?bool = null;

/// `GHOZTTY_VIEWER_PAGE_GDIFLUSH=1` (T4153): `placeCompPage` flushes the GDI
/// batch before it commits the page, a candidate for the 0-2 frames a divider
/// drag still shows the page a step off its address bar after T4149 (the page
/// commits from `WM_MOVE`, the host's GDI move reaches DWM on a frame of its
/// own). Default off until the night film (D104) says it helps. Read once.
fn pageGdiFlushOn() bool {
    if (page_gdiflush_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_VIEWER_PAGE_GDIFLUSH");
    page_gdiflush_state = v;
    if (v) log.info("viewer page commits flush GDI first (GHOZTTY_VIEWER_PAGE_GDIFLUSH, T4153)", .{});
    return v;
}

/// Put the page's container where the host window is, clipped to it (T4077),
/// and commit - under a held batch (`Host.holdCommits`) that commit waits and
/// goes up with the terminal panes and the divider bar. A no-op on the HWND
/// path. A host rebuilt since (device loss) gets a new container first.
pub fn placeCompPage(self: *ViewerPane) void {
    if (self.comp_fading) return;
    const old = self.comp_visual orelse return;
    const hwnd = self.hwnd orelse return;
    const win = self.parent_window;
    const h = if (win.chrome_host) |*h| h else return;
    if (h.epoch != self.comp_epoch) {
        self.comp_visual = null;
        commit_coherence.forget(@intFromPtr(old));
        chrome_comp.Host.releaseRef(old);
        self.dropCompPageVis();
        self.dropCompRound();
        // The band hung in the old tree (T4078): the bar's next paint (asked
        // for by `attachCompPage`) hangs it again, in front of the new one.
        self.band.drop(null);
        self.cards.drop(null);
        chrome_comp.Host.releaseBand(&self.toc_slide);
        if (!self.attachCompPage()) {
            log.warn("viewer pane {s}: page lost its container after a host rebuild", .{self.paneId()});
            return;
        }
    }
    const vis = self.comp_visual.?;
    const top = win.hwnd orelse return;
    const shown = w32.GetWindowLongW(hwnd, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE != 0;
    var rc: w32.RECT = undefined;
    if (w32.GetClientRect(hwnd, &rc) == 0) return;
    var pts = [2]w32.POINT{ .{ .x = rc.left, .y = rc.top }, .{ .x = rc.right, .y = rc.bottom } };
    _ = w32.MapWindowPoints(hwnd, top, &pts, 2);
    // Under the error card the page comes down: the card is the host's own
    // paint, under the pane layer (T4084). Otherwise the host's slot cut to
    // the pane card's shape, rounded corners and all (T4086).
    const clip = comp_drag.viewerPose(pts[0].x, pts[0].y, pts[1].x, pts[1].y, viewer_comp.pageShows(shown, self.state == .failed), self.comp_shape).clip;
    // The divider drag's composition thread shares the device (T2770).
    const cdt = win.comp_drag_thread;
    const take = if (cdt) |t| !t.lockedByMe() else false;
    if (take) cdt.?.acquire();
    defer if (take) cdt.?.release();
    // The thread's next tick writes its pose again over this one (T4085),
    // as it does for a terminal pane's (`Surface.syncTreeVisual`).
    defer if (cdt) |t| t.invalidate();
    // T4153 A/B (`GHOZTTY_VIEWER_PAGE_GDIFLUSH=1`): push this thread's
    // batched GDI work - the host's moved card and nav - to the kernel
    // before the page's commit, so the two stop straddling a DWM frame.
    if (pageGdiFlushOn()) _ = w32.GdiFlush();
    // The address band first, uncommitted (T4078): the page's commit below
    // carries both, so page and bar can never land in different frames.
    const commits0 = h.commits;
    const hole = self.navHole();
    self.band.place(h, self.paneId(), pts[0].x, pts[0].y, rc.right - rc.left, rc.bottom - rc.top, shown, hole);
    // The open cards over the page, uncommitted too (T4084).
    var card_buf: [viewer_comp.max_cards + 2]viewer_comp.Card = undefined;
    const cards = self.openCards(&card_buf);
    if (cards.len > 0) self.ensureLayeredHost(hwnd);
    self.cards.place(h, vis, hwnd, self.paneId(), pts[0].x, pts[0].y, rc.right - rc.left, rc.bottom - rc.top, shown, cards, false);
    // The band's and the mirror's containers are clipped to the page (T4085):
    // a no-op at rest, where their pieces already sit inside the host, and
    // the truth again after a drag thread narrowed them with the page.
    self.clipRiders(h, .{ .x = @floatFromInt(pts[0].x), .y = @floatFromInt(pts[0].y), .clip = clip });
    // The page under the band, not behind it (T4151), uncommitted: the
    // container's commit below carries it.
    self.placeCompPageVis();
    self.placeCompBackdrop(h, vis);
    h.panePlace(vis, pts[0].x, pts[0].y, clip, &self.comp_round, null) catch {
        const f = chrome_comp.Host.lastFailure();
        log.warn("viewer page place failed at {s}: hr=0x{x:0>8}", .{ f.stage, chrome_comp.hex(f.hr) });
    };
    // The oracle for the card's corners on the page (T4086).
    log.debug("viewer comp clip pane={s} right={d:.0} bottom={d:.0} top_radius={d:.1} bottom_radius={d:.1} object={}", .{
        self.paneId(), clip.right, clip.bottom, clip.top_radius, clip.bottom_radius, self.comp_round != null,
    });
    // The same inputs in a ReleaseSafe film (T4419): which one is a step stale.
    Window.traceViewerComp(hwnd, rc.right - rc.left, rc.bottom - rc.top, clip.right, clip.bottom, if (self.comp_shape.rect) |s| s.right else -1, self.band.w, if (self.page_rect) |p| p.right else -1);
    // Where the page itself starts in its host (T4079): a harness that
    // measured the page's child window has none to measure on this path.
    // `drawn_top` is where the page's visual actually sits in the host
    // (T4151): the same as `top` once the two agree.
    if (self.page_rect) |pr| log.debug("viewer comp page host={d} top={d} left={d} bottom={d} drawn_top={d}", .{
        @intFromPtr(hwnd), pr.top, pr.left, pr.bottom, if (self.comp_page_at) |a| a.y else -1,
    });
    if (self.band.live(h)) {
        const ext = viewer_comp.bandExtent(self.band.w, self.band.h, rc.right - rc.left, rc.bottom - rc.top);
        log.debug("viewer comp place pane={s} page={d},{d} band={d},{d} band_size={d}x{d} host={d}x{d} shown={} hole={} commits={d}", .{
            self.paneId(), pts[0].x,         pts[0].y,          self.band.x, self.band.y,
            ext[0],        ext[1],           rc.right - rc.left, rc.bottom - rc.top, shown,
            hole != null,  h.commits -% commits0,
        });
    }
}

/// The visuals riding the page container's offset (T4085): the address band
/// (T4078) and the card mirror (T4084), each when it hangs in `h`'s tree.
fn riders(self: *ViewerPane, h: *const chrome_comp.Host) [3]?chrome_comp.Obj {
    return .{
        if (self.band.live(h)) self.band.vis.visual else null,
        if (self.cards.live(h)) self.cards.vis.visual else null,
        if (h.bandCurrent(&self.toc_slide)) self.toc_slide.visual else null,
    };
}

/// Write `pose` - the page container's - to the riders' containers,
/// uncommitted: the page's own placement commits them with it. A rounded
/// clip goes through the page's own clip object (T4086), which the riders
/// share - they sit in the page's frame - so the band's top corners round
/// with the page's and the drag thread's one edge write moves all three.
fn clipRiders(self: *ViewerPane, h: *chrome_comp.Host, pose: comp_tree.Pose) void {
    for (self.riders(h)) |r| if (r) |v| {
        // The oracle scores every commit for this page and its riders apart
        // (T4074, `GHOZTTY_COMMIT_COHERENCE=1`).
        if (self.comp_visual) |page| commit_coherence.pair(@intFromPtr(page), @intFromPtr(v));
        h.paneClip(v, pose.clip, &self.comp_round) catch {
            log.warn("viewer pane {s}: a rider's clip failed (T4086)", .{self.paneId()});
            continue;
        };
        if (!chrome_comp.writePose(v, self.comp_round, pose, null, 0, 0)) log.warn("viewer pane {s}: a rider's clip write failed (T4085)", .{self.paneId()});
    };
}

/// Window thread: the card shape the window path just cut into the host's
/// region (T4086). The page's container takes it as its clip at once, as a
/// terminal pane's visual does (`Surface.setTreeShape`).
pub fn setCompShape(self: *ViewerPane, shape: comp_tree.Shape) void {
    if (std.meta.eql(self.comp_shape, shape)) return;
    self.comp_shape = shape;
    if (self.comp_visual == null) return;
    if (shape.rect) |r| {
        log.debug("viewer comp shape pane={s} {d},{d}-{d},{d} radius={d:.1} square_top={}", .{ self.paneId(), r.left, r.top, r.right, r.bottom, shape.radius, shape.square_top });
    } else log.debug("viewer comp shape pane={s} none", .{self.paneId()});
    self.placeCompPage();
}

/// Put the page's own visual at the page's Bounds origin inside its
/// container (T4151), uncommitted - the caller's commit carries it. Written
/// only when it moved: the band's height changes with the bar's shown state
/// and the scale, not with a drag.
fn placeCompPageVis(self: *ViewerPane) void {
    const vis = self.comp_page_vis orelse return;
    const at = viewer_comp.pageVisualAt(if (self.page_rect) |r| .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom } else null);
    if (self.comp_page_at) |was| if (std.meta.eql(was, at)) return;
    chrome_comp.Host.viewerPageAt(vis, at) catch {
        const f = chrome_comp.Host.lastFailure();
        log.warn("viewer pane {s}: page visual offset failed at {s}: hr=0x{x:0>8} (T4151)", .{ self.paneId(), f.stage, chrome_comp.hex(f.hr) });
        return;
    };
    self.comp_page_at = at;
}

/// Lay the page's colour behind the page (T4152), uncommitted - the
/// caller's commit carries it. A change of colour, of the page's top, or of
/// whether the page is an opaque ready one is the only write; a failure is
/// logged once and leaves the page as it was before there was a backdrop.
fn placeCompBackdrop(self: *ViewerPane, h: *chrome_comp.Host, container: chrome_comp.Obj) void {
    const page = self.comp_page_vis orelse return;
    const fill = self.cardColors().fill;
    const rgb = (@as(u32, fill.r) << 16) | (@as(u32, fill.g) << 8) | @as(u32, fill.b);
    const r: ?viewer_comp.Rect = if (self.page_rect) |p| .{ .left = p.left, .top = p.top, .right = p.right, .bottom = p.bottom } else null;
    const want = viewer_comp.pageBackdrop(self.state == .ready, self.drawsOnGlass(), rgb, r);
    const was = self.comp_backdrop;
    h.viewerBackdrop(&self.comp_backdrop, container, page, want) catch {
        const f = chrome_comp.Host.lastFailure();
        log.warn("viewer pane {s}: page backdrop failed at {s}: hr=0x{x:0>8} (T4152)", .{ self.paneId(), f.stage, chrome_comp.hex(f.hr) });
        chrome_comp.Host.releaseBackdrop(&self.comp_backdrop);
        return;
    };
    const now = self.comp_backdrop;
    if (was.shown != now.shown or !std.meta.eql(was.rgb, now.rgb) or !std.meta.eql(was.top, now.top)) {
        if (want) |b| {
            log.debug("viewer comp backdrop pane={s} rgb=0x{x:0>6} top={d} (T4152)", .{ self.paneId(), b.rgb, b.top });
        } else log.debug("viewer comp backdrop pane={s} none (T4152)", .{self.paneId()});
    }
}

/// The page's own visual goes with the container it hangs in (T4151), and
/// the backdrop behind it with it (T4152).
pub fn dropCompPageVis(self: *ViewerPane) void {
    if (self.comp_page_vis) |v| chrome_comp.Host.releaseRef(v);
    self.comp_page_vis = null;
    self.comp_page_at = null;
    chrome_comp.Host.releaseBackdrop(&self.comp_backdrop);
}

/// The rounded clip object goes with the container it clipped.
pub fn dropCompRound(self: *ViewerPane) void {
    if (self.comp_round) |c| chrome_comp.Host.releaseRef(c);
    self.comp_round = null;
}

/// What the divider drag's composition thread moves for this pane (T4085):
/// the page's container and the visuals riding its offset, at `pose`.
pub const CompDragVisuals = struct {
    page: chrome_comp.Obj,
    /// The rounded clip object the page and its riders share (T4086), when
    /// the card has corners.
    rounded: ?chrome_comp.Obj,
    riders: [3]?chrome_comp.Obj,
    pose: comp_tree.Pose,
    /// The slot's size (the host's client size the layout is about to give).
    w: i32,
    h: i32,
};

/// Window thread, a drag move in the composition tree (T4085): the page's
/// container - and the band and card mirror riding its offset - drawn at
/// `at` (top-level client px, where the layout is about to put the host),
/// ahead of the layout pass that moves the host there, as
/// `Surface.preplaceTreeAt` does for a terminal pane. The caller holds the
/// host's batch and the drag thread's lock, so it goes up in the move's one
/// commit. The page's web content keeps the size it has until the pass
/// resizes the controller: a page that grew shows desk past its old edge.
/// Null on the HWND path, or under a host rebuilt since the page was hung
/// (the pass's `placeCompPage` re-attaches it).
pub fn preplaceCompAt(self: *ViewerPane, at: w32.RECT) ?CompDragVisuals {
    const vis = self.comp_visual orelse return null;
    const h = if (self.parent_window.chrome_host) |*host| host else return null;
    if (h.epoch != self.comp_epoch) return null;
    const pose = self.compPoseAt(at) orelse return null;
    self.clipRiders(h, pose);
    self.placeCompPageVis();
    h.panePlace(vis, at.left, at.top, pose.clip, &self.comp_round, null) catch {
        const f = chrome_comp.Host.lastFailure();
        log.warn("viewer page preplace failed at {s}: hr=0x{x:0>8}", .{ f.stage, chrome_comp.hex(f.hr) });
        return null;
    };
    return .{ .page = vis, .rounded = self.comp_round, .riders = self.riders(h), .pose = pose, .w = at.right - at.left, .h = at.bottom - at.top };
}

/// The pose the page container takes in the slot `at` (top-level client
/// px), as `preplaceCompAt` writes it: null with no host window. Also what
/// the commit-coherence oracle reads a page's edges from (T4330).
pub fn compPoseAt(self: *ViewerPane, at: w32.RECT) ?comp_tree.Pose {
    const hwnd = self.hwnd orelse return null;
    const shown = w32.GetWindowLongW(hwnd, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE != 0;
    // The card shape carried to the slot's size, as a terminal pane's is
    // (`Surface.preplaceTreeAt`); the pass's region cut sets the true one.
    var rc: w32.RECT = undefined;
    const shape = if (w32.GetClientRect(hwnd, &rc) != 0)
        comp_drag.reshape(self.comp_shape, rc.right - rc.left, rc.bottom - rc.top, at.right - at.left, at.bottom - at.top)
    else
        self.comp_shape;
    return comp_drag.viewerPose(at.left, at.top, at.right, at.bottom, viewer_comp.pageShows(shown, self.state == .failed), shape);
}

/// The viewer's own cards that are open over the page right now (T4084), in
/// host client pixels: every shown child of the host this app painted -
/// the find card, the contents card - other than the nav bar, whose band has
/// its own visual. Read from the windows themselves, so a card added later
/// is covered without being named here.
fn openCards(self: *ViewerPane, buf: []viewer_comp.Card) []const viewer_comp.Card {
    const host = self.hwnd orelse return buf[0..0];
    const nav_hwnd: ?w32.HWND = if (self.nav) |n| n.hwnd else null;
    var n: usize = 0;
    var child = w32.GetWindow(host, w32.GW_CHILD);
    while (child) |c| : (child = w32.GetWindow(c, w32.GW_HWNDNEXT)) {
        if (n == buf.len) break;
        if (nav_hwnd != null and c == nav_hwnd.?) continue;
        if (w32.GetWindowLongW(c, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE == 0) continue;
        if (!isOwnChrome(c)) continue;
        var r: w32.RECT = undefined;
        if (w32.GetWindowRect(c, &r) == 0) continue;
        var pts = [2]w32.POINT{ .{ .x = r.left, .y = r.top }, .{ .x = r.right, .y = r.bottom } };
        _ = w32.MapWindowPoints(null, host, &pts, 2);
        buf[n] = .{
            .rect = .{ .left = pts[0].x, .top = pts[0].y, .right = pts[1].x, .bottom = pts[1].y },
            .radius = self.cardRadius(c),
        };
        n += 1;
    }
    return buf[0..n];
}

/// The corner radius `card`'s window region rounds at (T4094), read from
/// the number its owner cut the region with: the find card's
/// (`viewer_find.cornerRegion`) and the compact contents card's
/// (`ViewerTOCPanel.RgnKey`). Any other card - the gutter contents card
/// among them - has no region and is square.
fn cardRadius(self: *const ViewerPane, card: w32.HWND) f32 {
    if (self.find_bar) |bar| if (bar.hwnd == card) return bar.corner_radius;
    if (self.toc) |panel| if (panel.hwnd == card) {
        const key = panel.applied_rgn orelse return 0;
        return if (key.round) @floatFromInt(key.r) else 0;
    };
    return 0;
}

/// The card mirror reads the host's own surface, which only a layered
/// window has apart from its parent's (T4084). A window that lifts its GDI
/// chrome onto a layer already made it one (T1787, T2576); in one that did
/// not, the pane takes the same opaque layer the first time a card opens.
fn ensureLayeredHost(self: *ViewerPane, hwnd: w32.HWND) void {
    const ex: u32 = @bitCast(w32.GetWindowLongW(hwnd, w32.GWL_EXSTYLE));
    if (ex & w32.WS_EX_LAYERED != 0) return;
    log.info("viewer pane {s}: host made an opaque layer for the card mirror (T4084)", .{self.paneId()});
    self.composeOpaque();
}

/// A card of the host's opened, closed, moved or resized (T4084), from its
/// own `WM_WINDOWPOSCHANGED`: the mirror over a composition-hosted page
/// follows, in the page's commit. A no-op on the HWND path.
pub fn compCardsChanged(self: *ViewerPane) void {
    if (self.comp_visual == null) return;
    self.placeCompPage();
}

/// Whether the contents card's slide goes in the pane layer (T4095): the
/// page is a visual there, in front of everything the host's own
/// DirectComposition target shows, so a slide on that target runs under
/// the page.
pub fn compSlideInPane(self: *const ViewerPane) bool {
    if (self.comp_visual == null) return false;
    const h = if (self.parent_window.chrome_host) |*h| h else return false;
    return viewer_comp.slideLayer(true, h.epoch == self.comp_epoch) == .pane;
}

/// The contents card's slide over a composition-hosted page (T4095): `px`
/// (premultiplied, `w` x `hgt`) goes up in front of the page's container,
/// its top at `y` and its x along `plan` (host-client pixels) on the
/// compositor's clock, placed and committed with the page and waited on to
/// reach DWM - so the card's window can be hidden next. False on any
/// failure (logged; the slide visual is taken down).
pub fn compSlidePlay(self: *ViewerPane, px: []const u32, w: i32, hgt: i32, y: i32, plan: toc_layout.SlidePlan) bool {
    const page = self.comp_visual orelse return false;
    const win = self.parent_window;
    const h = if (win.chrome_host) |*h| h else return false;
    if (h.epoch != self.comp_epoch) return false;
    // The divider drag's composition thread shares the device (T2770).
    const cdt = win.comp_drag_thread;
    const take = if (cdt) |t| !t.lockedByMe() else false;
    if (take) cdt.?.acquire();
    defer if (take) cdt.?.release();
    const first = !h.bandCurrent(&self.toc_slide);
    h.slideUpload(&self.toc_slide, page, px, w, hgt) catch return self.compSlideFailed(h);
    h.slidePlay(&self.toc_slide, y, plan.c, plan.span_s, plan.end_x) catch return self.compSlideFailed(h);
    if (first) log.info("viewer pane {s}: contents slide visual up in front of the page's container (T4095) {d}x{d}", .{ self.paneId(), w, hgt });
    // The container takes the page's offset and clip as a rider, and the
    // page's commit carries the slide.
    self.placeCompPage();
    h.waitCommit();
    return true;
}

fn compSlideFailed(self: *ViewerPane, h: *chrome_comp.Host) bool {
    const f = chrome_comp.Host.lastFailure();
    log.warn("viewer pane {s}: contents slide visual failed at {s}: hr=0x{x:0>8} (T4095)", .{ self.paneId(), f.stage, chrome_comp.hex(f.hr) });
    h.bandDrop(&self.toc_slide);
    return false;
}

/// Take the contents card's slide visual down (T4095): the card's window
/// is the card again. Commits.
pub fn compSlideDrop(self: *ViewerPane) void {
    if (self.toc_slide.visual == null) return;
    const win = self.parent_window;
    if (win.chrome_host) |*h| {
        const cdt = win.comp_drag_thread;
        const take = if (cdt) |t| !t.lockedByMe() else false;
        if (take) cdt.?.acquire();
        defer if (take) cdt.?.release();
        h.bandDrop(&self.toc_slide);
    } else chrome_comp.Host.releaseBand(&self.toc_slide);
}

/// The live address EDIT's rect in host client pixels while it is on screen
/// (T4078): what the band visual cuts out for it.
fn navHole(self: *ViewerPane) ?viewer_comp.Rect {
    const nav = self.nav orelse return null;
    const host = self.hwnd orelse return null;
    return nav.editHole(host);
}

/// The nav band was just painted (T4078), from `ViewerNavBar.paintBuffered`:
/// `px` holds `hgt` rows `stride` pixels apart, the band its left `w`
/// columns, or null when it was painted with no buffer to read back. A
/// composition-hosted page's band visual takes the new picture; a no-op on
/// the HWND path.
pub fn navBandPainted(self: *ViewerPane, px: ?[]const u32, stride: i32, w: i32, hgt: i32) void {
    const page = self.comp_visual orelse return;
    const win = self.parent_window;
    const h = if (win.chrome_host) |*h| h else return;
    // A rebuilt host: `placeCompPage` re-attaches the page, then asks again.
    if (h.epoch != self.comp_epoch) return;
    const cdt = win.comp_drag_thread;
    const take = if (cdt) |t| !t.lockedByMe() else false;
    if (take) cdt.?.acquire();
    defer if (take) cdt.?.release();
    const pixels = px orelse {
        // Nothing to upload: the stale picture comes down, the GDI band shows.
        if (self.band.live(h)) {
            log.info("viewer pane {s}: address band painted without a buffer; GDI band shows (T4078)", .{self.paneId()});
            self.band.drop(h);
        }
        return;
    };
    // GDI may still be writing the section the band was painted into.
    _ = w32.GdiFlush();
    self.band.upload(h, page, self.paneId(), pixels, stride, w, hgt, self.navHole());
}

/// Fade the host to alpha 1 for a divider drag, or put it back (T4074,
/// `viewer_comp.dragFadeRefusal` says why and when). Alpha 1 rather than 0
/// keeps the host hit-tested. A host that was not layered is made so for the
/// drag and goes back to a plain child after it, so nothing outside a drag
/// changes how it composes.
pub fn setDragFade(self: *ViewerPane, on: bool) void {
    const hwnd = self.hwnd orelse return;
    if (!on) {
        const f = self.drag_fade orelse return;
        self.drag_fade = null;
        if (f.added_layered) {
            _ = w32.SetWindowLongW(hwnd, w32.GWL_EXSTYLE, f.ex_style);
            _ = w32.RedrawWindow(hwnd, null, null, w32.RDW_INVALIDATE | w32.RDW_ALLCHILDREN | w32.RDW_FRAME);
        } else _ = w32.SetLayeredWindowAttributes(hwnd, 0, 255, w32.LWA_ALPHA);
        log.info("viewer pane {s}: host shown again after the drag (T4074)", .{self.paneId()});
        return;
    }
    if (self.drag_fade != null) return;
    const win = self.parent_window;
    const h_opt: ?*chrome_comp.Host = if (win.chrome_host) |*h| h else null;
    const current = if (h_opt) |h| h.epoch == self.comp_epoch else false;
    const refusal = viewer_comp.dragFadeRefusal(.{
        .comp_page = self.comp_visual != null,
        .host_current = current,
        .band_live = if (h_opt) |h| current and self.band.live(h) else false,
        .edit_hole = self.band.holed or self.navHole() != null,
    });
    if (refusal) |why| {
        log.info("viewer pane {s}: host stays shown for the drag: {s} (T4074)", .{ self.paneId(), why });
        return;
    }
    const ex: u32 = w32.GetWindowLongW(hwnd, w32.GWL_EXSTYLE);
    const layered: u32 = @bitCast(w32.WS_EX_LAYERED);
    const added = ex & layered == 0;
    if (added) _ = w32.SetWindowLongW(hwnd, w32.GWL_EXSTYLE, ex | layered);
    if (w32.SetLayeredWindowAttributes(hwnd, 0, 1, w32.LWA_ALPHA) == 0) {
        if (added) _ = w32.SetWindowLongW(hwnd, w32.GWL_EXSTYLE, ex);
        log.warn("viewer pane {s}: host could not be faded for the drag; it stays shown (T4074)", .{self.paneId()});
        return;
    }
    self.drag_fade = .{ .ex_style = ex, .added_layered = added };
    log.info("viewer pane {s}: host faded for the drag (T4074) added_layered={}", .{ self.paneId(), added });
}

/// The address field went into or out of editing (T4078): the band visual
/// cuts the live EDIT's rect out, or closes the hole - after the band has
/// been repainted with the printed field back in it, so the hole never
/// closes over an empty field. A no-op on the HWND path.
pub fn navEditChanged(self: *ViewerPane) void {
    if (self.comp_visual == null) return;
    const nav = self.nav orelse return;
    if (!nav.editing) _ = w32.UpdateWindow(nav.hwnd);
    self.placeCompPage();
}

/// Take the composition side down (T4077): the controller reference (its
/// `Close` went through `controller`) and the container.
fn dropCompPage(self: *ViewerPane) void {
    // The drop target first (T4079): a drag in progress may still hold it,
    // so it is cut loose from the pane rather than freed.
    if (self.comp_drop) |d| {
        if (self.hwnd) |h| _ = w32.RevokeDragDrop(h);
        d.pane = null;
        d.release();
        self.comp_drop = null;
    }
    if (self.comp_v3) |v| {
        v.release();
        self.comp_v3 = null;
    }
    if (self.comp_uia_host) |u| {
        // A client may still hold it; it offers no override from here on.
        u.detach();
        self.comp_uia_host = null;
    }
    if (self.comp_cursor_handler) |h| {
        h.release();
        self.comp_cursor_handler = null;
    }
    self.comp_pointer = null;
    if (self.comp_controller) |c| {
        c.release();
        self.comp_controller = null;
    }
    self.comp_tracking = false;
    self.comp_parked = false;
    const vis = self.comp_visual orelse return;
    self.comp_visual = null;
    commit_coherence.forget(@intFromPtr(vis));
    self.dropCompPageVis();
    self.dropCompRound();
    if (self.parent_window.chrome_host) |*h| {
        if (h.epoch == self.comp_epoch) {
            self.band.drop(h);
            self.cards.drop(h);
            h.bandDrop(&self.toc_slide);
            return h.paneDrop(vis);
        }
    }
    self.band.drop(null);
    self.cards.drop(null);
    chrome_comp.Host.releaseBand(&self.toc_slide);
    chrome_comp.Host.releaseRef(vis);
}

/// Forward a host-window mouse message to a composition-hosted page
/// (T4077): the page has no window of its own, so nothing else delivers
/// it. True when the message was the page's.
fn forwardCompMouse(self: *ViewerPane, hwnd: w32.HWND, msg: u32, wparam: usize, lparam: isize) bool {
    const c = self.comp_controller orelse return false;
    const page = self.page_rect orelse return false;
    if (msg == w32.WM_MOUSELEAVE) {
        self.comp_tracking = false;
        _ = c.sendMouseInput(.leave, 0, 0, .{ .x = 0, .y = 0 });
        return true;
    }
    const kind = iface.MouseEventKind.fromMessage(msg) orelse return false;
    var pt: w32.POINT = .{
        .x = @as(i16, @truncate(lparam & 0xFFFF)),
        .y = @as(i16, @truncate((lparam >> 16) & 0xFFFF)),
    };
    if (viewer_comp.screenPoint(msg)) _ = w32.ScreenToClient(hwnd, &pt);
    const captured = w32.GetCapture() == hwnd;
    const at = viewer_comp.pagePoint(
        .{ .left = page.left, .top = page.top, .right = page.right, .bottom = page.bottom },
        .{ .x = pt.x, .y = pt.y },
        captured,
    ) orelse return false;
    const keys: u32 = @truncate(wparam & 0xFFFF);
    switch (kind) {
        .left_down, .right_down, .middle_down, .x_down => _ = w32.SetCapture(hwnd),
        .left_up, .right_up, .middle_up, .x_up => {
            // The up message's keys no longer carry the button that rose.
            if (keys & viewer_comp.mk_buttons == 0 and captured) _ = w32.ReleaseCapture();
        },
        .move => if (!self.comp_tracking) {
            var tme: w32.TRACKMOUSEEVENT = .{ .cbSize = @sizeOf(w32.TRACKMOUSEEVENT), .dwFlags = w32.TME_LEAVE, .hwndTrack = hwnd, .dwHoverTime = 0 };
            self.comp_tracking = w32.TrackMouseEvent(&tme) != 0;
        },
        else => {},
    }
    _ = c.sendMouseInput(kind, keys, viewer_comp.mouseData(msg, wparam), .{ .x = at.x, .y = at.y });
    return true;
}

/// The page's cursor over a composition-hosted page (T4077). True when set.
fn compCursor(self: *ViewerPane, hwnd: w32.HWND, lparam: isize) bool {
    if (@as(u16, @truncate(@as(usize, @bitCast(lparam)) & 0xFFFF)) != w32.HTCLIENT) return false;
    return self.applyCompCursor(hwnd);
}

/// Set the page's cursor when the mouse is over the page (T4077; shared with
/// T4079's `CursorChanged`). True when set.
fn applyCompCursor(self: *ViewerPane, hwnd: w32.HWND) bool {
    const c = self.comp_controller orelse return false;
    const page = self.page_rect orelse return false;
    var pt: w32.POINT = undefined;
    if (w32.GetCursorPos_(&pt) == 0) return false;
    _ = w32.ScreenToClient(hwnd, &pt);
    _ = viewer_comp.pagePoint(
        .{ .left = page.left, .top = page.top, .right = page.right, .bottom = page.bottom },
        .{ .x = pt.x, .y = pt.y },
        false,
    ) orelse return false;
    const cur = c.cursor() orelse return false;
    _ = w32.SetCursor(@ptrCast(cur));
    return true;
}

/// Take ownership of a live controller and bring it up to the pane's current
/// state — which may have moved on entirely while creation was in flight: the
/// pane can have been resized, hidden, focused and DPI-changed since `start`.
fn adoptController(self: *ViewerPane, c: *iface.ICoreWebView2Controller) void {
    self.controller = c;
    self.state = .ready;
    self.failure = null;

    // DPI first: bounds are physical pixels, and a view that rasterizes at a
    // different scale than its bounds were computed at is the defect this
    // ordering exists to avoid.
    if (c.queryV3()) |c3| {
        defer c3.release();
        _ = c3.setShouldDetectMonitorScaleChanges(false);
        _ = c3.setRasterizationScale(self.scale);
    } else {
        log.debug("runtime has no ICoreWebView2Controller3; scale follows the monitor", .{});
    }

    self.syncBounds();
    _ = c.setVisible(self.visible or self.render_hidden);
    self.applyColorScheme();
    // Before the first document, so a page on glass never flashes white.
    self.applyGlass();
    self.subscribeNewWindowRequested();
    self.subscribeWindowCloseRequested();
    self.subscribeAcceleratorKey();
    self.subscribeGotFocus();
    self.subscribeDocumentTitle();
    self.subscribeFavicon();
    self.subscribeProcessFailed();
    // Before the navigation below, and that ordering is the contract: a script
    // registered after a page has started loading does not reach that page, so
    // the very first document a pane shows would be the one without a toolbar.
    self.subscribeBridge();
    // Also before the navigation, and for a sharper reason: a file-mode pane's
    // very first request IS the template's document, so an interception
    // registered after `Navigate` would miss the page it exists to serve.
    self.subscribeFileMode();
    // And the large-picture folder (T3241): a mapping only reaches documents
    // navigated after it.
    if (self.pending) |p| self.mapImageScratch(p.alloc);
    // Before the navigation too, so the FIRST commit already updates the
    // address bar and the history buttons (T159).
    self.subscribeHistory();
    // And the link policy (T392) — before the navigation like everything
    // else, though its first decision is the template load it allows.
    self.subscribeNavigationStarting();
    if (self.focused and self.visible) _ = c.moveFocus(.programmatic);

    // Last, so the page starts loading into a view that is already the right
    // size, scale and scheme — a navigation that begins before the bounds are
    // set lays the document out twice and the user sees the reflow.
    //
    // An ADOPTED popup takes the other branch (T163): the runtime navigates the
    // view we hand it, and a `Navigate` of our own would race that and sever the
    // opener↔popup relationship this whole path exists to keep. Every
    // subscription above is deliberately already in place — completing the
    // deferral is what starts the popup's navigation, so a bridge script or a
    // link policy registered afterwards would miss the popup's first document.
    if (self.popup) |req| {
        self.popup = null;
        defer req.release();
        if (c.coreWebView()) |web| {
            defer web.release();
            req.answer(web);
        } else {
            log.warn("adopted popup has no web view; it will not open", .{});
        }
    } else {
        self.applyNavigation();
    }

    // A controller born hidden missed the trim and delayed suspend (T4633).
    if (!self.visible and !self.render_hidden and !self.warm_park) self.applySleep(false);
    // A screen reader may have changed while creation was in flight.
    if (self.hosting) |chosen| {
        if (!self.rehost_pending and viewer_comp.needsRehost(chosen, currentHosting(viewer_comp.enabled()))) self.postRehost();
    }

    // Stop painting the empty background: from here the controller owns the
    // pixels.
    if (self.hwnd) |h| _ = w32.InvalidateRect(h, null, 1);
}

/// Register the popup handler on a freshly adopted controller. Non-fatal: a
/// pane that fails to subscribe still shows its page, it just lets WebView2
/// open its own popup window for a `target=_blank` — a degradation, not a
/// broken pane, so it must not take the navigation down with it.
fn subscribeNewWindowRequested(self: *ViewerPane) void {
    std.debug.assert(self.new_window_handler == null);
    const c = self.controller orelse return;
    const p = self.pending orelse return;
    const web = c.coreWebView() orelse return;
    defer web.release();

    const handler = NewWindowRequestedHandler.create(p.alloc, p) catch return;
    // The token reference the handler borrows. Taken BEFORE the object can
    // reach a runtime that might release it, so the hook can never give back a
    // reference that was never taken.
    p.refs += 1;
    if (!web.addNewWindowRequested(@ptrCast(handler))) {
        log.warn("add_NewWindowRequested failed; popups will open their own window", .{});
        handler.release(); // takes the borrowed token reference with it
        return;
    }
    self.new_window_handler = handler;
}

/// Register the `window.close()` hook on a freshly adopted controller (T163).
/// Non-fatal like every other subscription: a pane that fails to subscribe
/// still shows its page, an adopted popup just cannot close itself — which is
/// a degradation the user can work around with the pane's own close, not a
/// broken pane.
///
/// Registered on EVERY viewer, not only on adopted popups, and that is the
/// simplification: Chromium only honors `window.close()` on a window a script
/// opened, so on a pane the user opened this never fires and there is no second
/// case to keep in step.
fn subscribeWindowCloseRequested(self: *ViewerPane) void {
    std.debug.assert(self.window_close_handler == null);
    const c = self.controller orelse return;
    const p = self.pending orelse return;
    const web = c.coreWebView() orelse return;
    defer web.release();

    const handler = WindowCloseRequestedHandler.create(p.alloc, p) catch return;
    // Same ordering rule as above: the borrowed token reference is taken BEFORE
    // the object can reach a runtime that might release it.
    p.refs += 1;
    if (!web.addWindowCloseRequested(@ptrCast(handler))) {
        log.warn("add_WindowCloseRequested failed; window.close() will do nothing", .{});
        handler.release(); // takes the borrowed token reference with it
        return;
    }
    self.window_close_handler = handler;
}

/// `ICoreWebView2AcceleratorKeyPressedEventHandler` (T394): the browser saw
/// a chord before the page did, and asks whether the host wants it.
const AcceleratorKeyPressedHandler = com.CallbackOwning(
    iface.IID_AcceleratorKeyPressedHandler,
    onAcceleratorKeyPressed,
    releasePendingToken,
);

/// Register the accelerator handler on a freshly adopted controller (T394).
/// Non-fatal like every other subscription: a pane that fails here still
/// shows its page, the app keybinds just stay dead inside it — the pre-T394
/// state, as a degradation instead of the default.
fn subscribeAcceleratorKey(self: *ViewerPane) void {
    std.debug.assert(self.accel_handler == null);
    const c = self.controller orelse return;
    const p = self.pending orelse return;

    const handler = AcceleratorKeyPressedHandler.create(p.alloc, p) catch return;
    p.refs += 1;
    if (!c.addAcceleratorKeyPressed(@ptrCast(handler))) {
        log.warn("add_AcceleratorKeyPressed failed; app keybinds stay dead in this pane", .{});
        handler.release(); // takes the borrowed token reference with it
        return;
    }
    self.accel_handler = handler;
    log.debug("accelerator handler registered", .{});
}

/// `ICoreWebView2FocusChangedEventHandler` on the controller's `GotFocus`
/// (T1809). Its `Invoke` args is a bare `IUnknown` that carries nothing.
const GotFocusHandler = com.CallbackOwning(
    iface.IID_FocusChangedHandler,
    onGotFocus,
    releasePendingToken,
);

/// Register the `GotFocus` handler on a freshly adopted controller (T1809).
/// Non-fatal: a pane that fails here still works, and only a click straight
/// into the page misses the active-pane move (the pre-T1809 state).
fn subscribeGotFocus(self: *ViewerPane) void {
    std.debug.assert(self.got_focus_handler == null);
    const c = self.controller orelse return;
    const p = self.pending orelse return;

    const handler = GotFocusHandler.create(p.alloc, p) catch return;
    p.refs += 1;
    if (!c.addGotFocus(@ptrCast(handler))) {
        log.warn("add_GotFocus failed; a click into the page will not make this the active pane", .{});
        handler.release(); // takes the borrowed token reference with it
        return;
    }
    self.got_focus_handler = handler;
    log.debug("got-focus handler registered", .{});
}

fn onGotFocus(
    p: *Pending,
    sender: ?*iface.ICoreWebView2Controller,
    args: ?*anyopaque,
) com.HRESULT {
    _ = sender;
    _ = args;
    const self = p.pane orelse return com.S_OK;
    const hwnd = self.hwnd orelse return com.S_OK;
    log.debug("page got focus", .{});
    _ = w32.PostMessageW(hwnd, WM_APP_VIEWER_GOT_FOCUS, 0, 0);
    return com.S_OK;
}

/// Make this pane its tab's active pane: relabel the tab after it (T92) and
/// move the unfocused-split dim onto the pane the user left (T74). Shared by
/// host WM_SETFOCUS, WebView2 GotFocus (T1809) and address EDIT focus (T4662).
/// Idempotent.
///
/// `heroOnPaneFocused` is deliberately NOT here: hero excludes viewers (T90g).
///
/// Not while the window is closing (T1356). Our own `deinit` closes the
/// WebView2 controller, and that close pumps messages: a focus change
/// dispatched during it would ask a window whose panes are being freed to
/// re-place every overlay it owns.
///
/// Only a pane that is IN a tab's tree (T1895). `GotFocus` arrives as a
/// POSTED message, so it can land after the pane was closed: a closed pane
/// is parked for undo (T1825), still alive and out of every tree, and making
/// it the active pane pointed every window-targeted verb (`+set-banner
/// --target=<window>`) at a pane nobody can see. The pane's own tab, not the
/// active one, for the reason App.zig's terminal arm gives (T249).
pub fn becomeActivePane(self: *ViewerPane) void {
    const pv = self.pane_view orelse return;
    const win = self.parent_window;
    if (win.closing) return;
    const tab = win.tabIndexOfPane(pv) orelse return;
    // T2127: a stale focus on a folded strip is not adopted.
    if (!win.adoptsFocus(tab, pv)) return;
    win.tab_active_pane[tab] = pv;
    win.refreshTabTitle(tab);
    win.updateDimOverlays();
}

/// The modifier state at Invoke time. The event args carry no modifiers by
/// design — the IDL says to ask `GetKeyState` — and the browser process is
/// blocked on this callback, so the state cannot go stale under us.
fn accelMods() inputpkg.Mods {
    return .{
        .ctrl = w32.GetKeyState(@as(i32, w32.VK_CONTROL)) < 0,
        .shift = w32.GetKeyState(@as(i32, w32.VK_SHIFT)) < 0,
        .alt = w32.GetKeyState(@as(i32, w32.VK_MENU)) < 0,
        .super = w32.GetKeyState(@as(i32, w32.VK_LWIN)) < 0 or
            w32.GetKeyState(@as(i32, w32.VK_RWIN)) < 0,
    };
}

/// Whether an app keybind chord is taken from the page for THIS pane, and
/// with `perform` carry it out (T1803). Consulted twice on purpose: once in
/// the Invoke (to decide `Handled` while the browser waits) and again when
/// the posted message lands (the config may have been reloaded in between;
/// the current table wins). Sequences (`leader`) stay with the page — a
/// viewer has no UI for a pending sequence prefix — and so do the page's own
/// editing and text-navigation chords (`viewer_accel.pageOwns`), which on
/// Mac the page claims before any binding is asked.
///
/// With `perform`, nothing may touch `self` afterwards: a closing action
/// frees this pane before the window returns.
fn bindingChord(self: *ViewerPane, vk: u16, extended: bool, mods: inputpkg.Mods, perform: bool) bool {
    if (viewer_accel.pageOwns(vk, mods)) return false;
    const event = viewer_accel.keyEventFor(vk, extended, mods) orelse return false;
    const pv = self.pane_view orelse return false;
    const chord = self.viewer_chord orelse return false;
    return chord(pv, event, perform);
}

/// Push the current `zoom_factor` to the web view (T161) — Mac's
/// `pushZoomToWebView`. Safe with no controller (a bare test pane).
fn pushZoom(self: *ViewerPane) void {
    const c = self.controller orelse return;
    if (!c.setZoomFactor(self.zoom_factor)) {
        log.warn("put_ZoomFactor failed; page zoom unchanged", .{});
    }
}

/// Apply a ctrl+plus/minus/0 zoom chord: step the factor and push it to the
/// page — Mac's `handleZoom`, with its exact step and clamp.
fn handleZoom(self: *ViewerPane, action: viewer_accel.ZoomAction) void {
    // An image pane zooms the PICTURE, not the document around it (T1183):
    // page zoom would scale the matte and the scrollbars with it and would
    // still have no idea what fit or 100% mean for this image.
    if (self.pending) |p| {
        if (self.imageZoomChord(p.alloc, action)) return;
    }
    self.zoom_factor = viewer_accel.steppedZoom(self.zoom_factor, action);
    self.pushZoom();
}

/// ctrl+C at an image pane (T1872): decode the viewed file and put the picture
/// on the clipboard (`image_copy.zig` says which formats and why).
///
/// The log line is the acceptance script's oracle: `viewer-image.ps1` section
/// K reads the clipboard back too, but a copy that never ran and a copy that
/// ran and was then overwritten look the same from the clipboard alone.
fn copyImage(self: *ViewerPane) void {
    const path = self.file_path orelse return;
    const p = self.pending orelse return;
    const result = image_copy.copyFile(p.alloc, path) orelse {
        log.info("viewer image copy pane={s} ok=false", .{self.paneId()});
        return;
    };
    log.info(
        "viewer image copy pane={s} ok=true size={d}x{d} png={s} png_bytes={d} file={}",
        .{ self.paneId(), result.width, result.height, @tagName(result.png), result.png_bytes, result.file },
    );
}

/// Perform a pane-scoped chord (T161) — Mac's `handle(_:)`.
pub fn handlePaneChord(self: *ViewerPane, chord: viewer_accel.PaneChord) void {
    switch (chord) {
        .reload => self.reloadContent(.chrome),
        .focus_address => _ = self.focusAddressBar(),
        .find => _ = self.openFind(),
        .find_next => _ = self.stepFindFromKeyboard(1),
        .find_previous => _ = self.stepFindFromKeyboard(-1),
    }
}

// -------------------------------------------------------------------------
// Find in page (T1184)
// -------------------------------------------------------------------------

/// The query currently in the field, as the pane remembers it.
fn findQuery(self: *const ViewerPane) []const u8 {
    return self.find_query[0..self.find_query_len];
}

/// Open the card and put the caret in it, selecting whatever query is already
/// there so the next keystroke replaces it — the browser rule, and the same one
/// `focusAddressBar` follows.
///
/// Returns false when this pane could never show a card (no window, or a pane
/// too narrow to hold a legible one), so ctrl+F falls through rather than being
/// silently swallowed.
pub fn openFind(self: *ViewerPane) bool {
    const bar = self.ensureFindBar() orelse return false;
    if (!self.placeFind()) return false;
    if (!self.find_open) {
        self.find_open = true;
        bar.clearResult();
        bar.show();
        // Re-place now that the card is visible: `placeFind` above measured a
        // hidden card, and the note line may have changed the height.
        _ = self.placeFind();
    }
    bar.focusField();
    // Re-running the search on open is what makes ctrl+F, Escape, ctrl+F come
    // back to the same highlights instead of to an empty page with a query
    // still sitting in the field.
    if (self.find_query_len > 0) self.pushFindQuery();
    // The acceptance script's oracle (T1184): a viewer pane is a browser
    // surface on a background test desktop, so nothing out there can read a
    // highlight off the screen. The pane states what it did instead.
    log.info("viewer find pane={s} state=open query={s}", .{ self.paneId(), self.findQuery() });
    return true;
}

/// The find card, built on first use (T3054). Null when the pane has no host
/// window or nav bar yet (nothing to parent a card to, so ctrl+F falls
/// through), or when the windows could not be created - the same "ctrl+F
/// does nothing" degradation the eager build had.
fn ensureFindBar(self: *ViewerPane) ?*ViewerFindBar {
    if (self.find_bar) |bar| return bar;
    const alloc = self.chrome_alloc orelse return null;
    const h = self.hwnd orelse return null;
    self.find_bar = ViewerFindBar.create(alloc, self, self.hinstance, h);
    if (self.find_bar == null) {
        log.warn("viewer find card could not be created; ctrl+F does nothing", .{});
    } else {
        log.debug("viewer pane {s}: find card built on first open", .{self.paneId()});
    }
    return self.find_bar;
}

/// Close the card, clear the page's highlights, and hand focus back to the
/// page.
///
/// Closing CLEARS rather than hides: highlights painted over a document nobody
/// is searching any more are just noise, and a browser's Escape does the same.
/// The QUERY is kept, which is why the page is told to clear explicitly rather
/// than by pushing an empty string.
pub fn closeFind(self: *ViewerPane) void {
    // The page is cleared unconditionally, ahead of the open check: the
    // highlights are the PAGE's state, and "close" must never be able to leave
    // them painted on a pane with no card to remove them with.
    if (self.pending) |p| self.executeScript(p.alloc, viewer_find.clear_call);
    if (!self.find_open) return;
    self.find_open = false;
    if (self.find_bar) |bar| {
        bar.clearResult();
        bar.hide();
    }
    log.info("viewer find pane={s} state=closed query={s}", .{ self.paneId(), self.findQuery() });
    // Focus back to the page, so the pane is usable again.
    if (self.controller) |c| _ = c.moveFocus(.programmatic);
}

pub fn toggleFind(self: *ViewerPane) void {
    if (self.find_open) self.closeFind() else _ = self.openFind();
}

/// Step to the next (+1) or previous (-1) match, wrapping.
pub fn stepFind(self: *ViewerPane, delta: i32) void {
    if (self.find_query_len == 0) return;
    const p = self.pending orelse return;
    self.executeScript(p.alloc, if (delta < 0)
        viewer_find.step_previous_call
    else
        viewer_find.step_next_call);
}

/// ctrl+G / F3 and their shifted twins: step the last search, re-opening the
/// card if it was closed. Returns false when there is nothing to step, so the
/// chord falls through instead of being eaten.
pub fn stepFindFromKeyboard(self: *ViewerPane, delta: i32) bool {
    if (self.find_query_len == 0) return false;
    if (!self.find_open) {
        if (!self.openFind()) return false;
    }
    self.stepFind(delta);
    return true;
}

/// The user typed in the card's field. Read the field, remember it, and push.
///
/// No debounce, deliberately: the page caches its text index between
/// keystrokes and rebuilds it only when the DOM actually moves, so a keystroke
/// costs a scan of a buffer that is already built. Mac's `setFindQuery` pushes
/// straight through for the same reason.
pub fn findQueryChanged(self: *ViewerPane) void {
    const bar = self.find_bar orelse return;
    var buf: [ViewerFindBar.query_utf8_cap]u8 = undefined;
    const text = viewer_find.truncateUtf8(bar.queryText(&buf), viewer_find.max_query);
    if (text.len == self.find_query_len and
        std.mem.eql(u8, self.findQuery(), text)) return;
    @memcpy(self.find_query[0..text.len], text);
    self.find_query_len = text.len;
    // An emptied field takes the count with it before the page answers: a
    // "3/17" hanging over an empty field is a claim about a search nobody is
    // running.
    if (text.len == 0) bar.clearResult();
    self.pushFindQuery();
}

fn pushFindQuery(self: *ViewerPane) void {
    const p = self.pending orelse return;
    var buf: [viewer_find.search_call_cap]u8 = undefined;
    self.executeScript(p.alloc, viewer_find.searchCall(&buf, self.findQuery()));
}

/// `find.js` reported a count (see its `post`).
fn applyFindMessage(self: *ViewerPane, msg: bridge.Find) void {
    const bar = self.find_bar orelse return;
    // A result for a query the user has already typed past is stale; the push
    // for the current one is already on its way.
    if (!std.mem.eql(u8, msg.query, self.findQuery())) return;
    const grew = bar.setResult(.{
        .total = msg.total,
        .index = msg.index,
        .truncated = msg.truncated,
    }, msg.note);
    // The honesty note is a whole extra LINE, so its arrival or departure
    // changes the card's height — a repaint alone would clip it.
    if (grew and self.find_open) _ = self.placeFind();
    log.info(
        "viewer find pane={s} state=count query={s} total={d} index={d} truncated={} note={s}",
        .{
            self.paneId(),
            msg.query,
            msg.total,
            msg.index,
            msg.truncated,
            msg.note orelse "-",
        },
    );
}

/// Re-arm the search after a navigation: the user script is re-injected into
/// the new document with no state, so an open card would be showing a count for
/// a page that is gone.
fn refreshFindAfterLoad(self: *ViewerPane) void {
    if (!self.find_open or self.find_query_len == 0) return;
    if (self.find_bar) |bar| bar.clearResult();
    self.pushFindQuery();
}

/// Position the card in the pane's content rect. Returns false when the pane is
/// too narrow to hold a legible one — the same "either it is readable or it is
/// absent" rule the nav bar's address field follows.
fn placeFind(self: *ViewerPane) bool {
    const bar = self.find_bar orelse return false;
    const h = self.hwnd orelse return false;
    var r: w32.RECT = undefined;
    if (w32.GetClientRect(h, &r) == 0) return false;
    const width = @max(r.right - r.left, 0);
    return bar.place(self.contentTop(width), width, self.scale);
}

/// Where the page starts: below the nav bar's band. The card hangs off the
/// CONTENT's top edge rather than the pane's (Mac anchors it to the web view
/// for the same reason), so anything that insets the page moves it too.
fn contentTop(self: *ViewerPane, width: i32) i32 {
    var top: i32 = 0;
    if (self.nav) |nav| {
        top += nav_layout.Layout.init(self.scale, width, nav.shown()).bar_h;
    }
    return top;
}

/// Whether the card's own field currently holds the caret — the input to
/// `viewer_find.Focus`.
fn findFieldFocused(self: *const ViewerPane) bool {
    const bar = self.find_bar orelse return false;
    return bar.fieldFocused();
}

/// Does this chord, arriving from the PAGE, mean "close find"?
///
/// Routed through the one precedence table rather than answered with an
/// `if (vk == VK_ESCAPE)`: the address field can hold the caret while the page
/// still has the accelerator hop, and in that case Escape belongs to the
/// abandoned address edit, not to find. `viewer_find.fieldKeyAction` is where
/// that order is written down and asserted.
fn findEscapeAction(
    self: *ViewerPane,
    vk: u16,
    mods: inputpkg.Mods,
) ?viewer_find.FieldKeyAction {
    const action = viewer_find.fieldKeyAction(vk, .{
        .ctrl = mods.ctrl,
        .shift = mods.shift,
        .alt = mods.alt,
        .super = mods.super,
    }, .{
        .address = if (self.nav) |nav| w32.GetFocus() == @as(?w32.HWND, nav.edit) else false,
        .diff_filter = self.diffFilterFocused(),
        .find = self.findFieldFocused(),
        .find_open = self.find_open,
    }) orelse return null;
    return if (action == .close_find) action else null;
}

/// Whether a chord is claimed by THIS pane while its content holds focus
/// (T161): the pane-scoped table and zoom are checked BEFORE the app keybind
/// table (design doc P7's ordering — ctrl+r must reload the pane, not reach
/// whatever the app binds it to), and the app table before the page.
fn claimsChord(self: *ViewerPane, vk: u16, extended: bool, mods: inputpkg.Mods) bool {
    // ctrl+C at an image pane copies the PICTURE (T1872), Mac's
    // `ViewerImageSurface.copy`. Ahead of everything, `pageOwns` included: the
    // page holds a bare `<img>` and has nothing to copy, so leaving the chord
    // to it is the silent no-op this exists to fix. Every other mode keeps
    // ctrl+C for the page's own selection.
    if (self.mode == .image and viewer_accel.copyChord(vk, mods)) return true;
    if (viewer_accel.zoomAction(vk, mods) != null) return true;
    if (viewer_accel.paneChord(vk, mods) != null) return true;
    // Escape closes find from the PAGE, not only from the card's field
    // (T1184): the highlights are the page's state and a browser's Escape
    // clears them from wherever the caret is. Claimed ONLY while the card is
    // up — the page keeps its own Escape the rest of the time, which is why
    // this is a live-state question that `viewer_accel`'s pure table cannot
    // answer.
    if (self.findEscapeAction(vk, mods) != null) return true;
    // Window-scoped chords that are not binding actions (T746). Checked BEFORE
    // the keybind table on purpose: ctrl+shift+n is still bound to the
    // cross-platform `new_window` default in the core set, so consulting the
    // table first is what made a focused viewer open a plain local window when
    // the user asked for the machine chooser.
    if (window_chord.classify(vk, mods, self.chordState()) != null) return true;
    return self.bindingChord(vk, extended, mods, false);
}

/// This pane's window state for the shared chord table (T1530).
///
/// Routed through `pane_view` rather than a raw back-pointer for the reason
/// the chord dispatch beside it is: a bare test pane has no parent window, and
/// it answers "no modes are on" rather than dereferencing one.
fn chordState(self: *ViewerPane) window_chord.State {
    const pv = self.pane_view orelse return .{};
    return pv.parentWindow().chordState();
}

/// A chord pressed in this pane's address or find field that the field's own
/// routes (`handleEditKey`, `handleEditChord`) did not take: does the APP's
/// keybind table want it (T2116)? Mac's menu key equivalents fire from a
/// focused text field; an EDIT would swallow them. `viewer_accel.fieldOffers`
/// keeps the field's editing chords and zoom with the field, and the rest goes
/// through the same claim and delivery as a chord pressed at the page.
pub fn claimFieldChord(self: *ViewerPane, vk: u16, lparam: isize) bool {
    const mods = accelMods();
    if (!viewer_accel.fieldOffers(vk, mods)) return false;
    const extended = (lparam & (1 << 24)) != 0;
    if (window_chord.classify(vk, mods, self.chordState()) == null and
        !self.bindingChord(vk, extended, mods, false)) return false;
    log.info("viewer field chord pane={s} vk=0x{x}", .{ self.paneId(), vk });
    return self.postAccel(vk, extended, mods);
}

/// Hand a claimed chord to `WM_APP_VIEWER_ACCEL`, one queue hop away: the
/// action may free this pane, and the caller is still inside its own handler.
fn postAccel(self: *ViewerPane, vk: u16, extended: bool, mods: inputpkg.Mods) bool {
    const hwnd = self.hwnd orelse return false;
    const wparam: usize = @as(usize, vk) | (@as(usize, @intFromBool(extended)) << 16);
    const lparam: isize = @as(u16, @bitCast(mods));
    _ = w32.PostMessageW(hwnd, WM_APP_VIEWER_ACCEL, wparam, lparam);
    return true;
}

fn onAcceleratorKeyPressed(
    p: *Pending,
    sender: ?*iface.ICoreWebView2Controller,
    args_opt: ?*iface.ICoreWebView2AcceleratorKeyPressedEventArgs,
) com.HRESULT {
    _ = sender;
    const self = p.pane orelse return com.S_OK;
    const args = args_opt orelse return com.S_OK;

    // Key-up halves of a chord are events too; only presses forward.
    const kind = args.keyEventKind() orelse return com.S_OK;
    switch (kind) {
        .key_down, .system_key_down => {},
        else => return com.S_OK,
    }

    const vk_u32 = args.virtualKey() orelse return com.S_OK;
    if (vk_u32 > 0xFFFF) return com.S_OK;
    const vk: u16 = @intCast(vk_u32);
    const status = args.physicalKeyStatus() orelse return com.S_OK;
    const extended = status.IsExtendedKey != 0;
    const mods = accelMods();

    log.debug("accel key vk=0x{x} ctrl={} shift={} alt={}", .{
        vk, mods.ctrl, mods.shift, mods.alt,
    });
    if (!self.claimsChord(vk, extended, mods)) return com.S_OK;

    // Ours. Claim it BEFORE returning (the browser is blocked on this very
    // decision), then run the action from the message loop — not from inside
    // the controller's own callback, where `close_surface` would tear the
    // controller down under its own Invoke frame.
    _ = args.setHandled(true);
    const hwnd = self.hwnd orelse return com.S_OK;
    const wparam: usize = @as(usize, vk) | (@as(usize, @intFromBool(extended)) << 16);
    const lparam: isize = @as(u16, @bitCast(mods));
    _ = w32.PostMessageW(hwnd, WM_APP_VIEWER_ACCEL, wparam, lparam);
    return com.S_OK;
}

/// `ICoreWebView2ProcessFailedEventHandler` (T3107): a process the page
/// depends on died or hung. Mac's `webViewWebContentProcessDidTerminate`.
const ProcessFailedHandler = com.CallbackOwning(
    iface.IID_ProcessFailedHandler,
    onProcessFailed,
    releasePendingToken,
);

/// Subscribe to `ProcessFailed`. Non-fatal like every subscription: a pane
/// that fails here still shows its page and only loses the recovery (the
/// pre-T3107 blank pane).
fn subscribeProcessFailed(self: *ViewerPane) void {
    std.debug.assert(self.process_failed_handler == null);
    const c = self.controller orelse return;
    const p = self.pending orelse return;
    const web = c.coreWebView() orelse return;
    defer web.release();

    const handler = ProcessFailedHandler.create(p.alloc, p) catch return;
    p.refs += 1;
    if (!web.addProcessFailed(@ptrCast(handler))) {
        log.warn("add_ProcessFailed failed; a crashed page will stay blank", .{});
        handler.release(); // takes the borrowed token reference with it
        return;
    }
    self.process_failed_handler = handler;
}

fn onProcessFailed(
    p: *Pending,
    sender: ?*iface.ICoreWebView2,
    args: ?*iface.ICoreWebView2ProcessFailedEventArgs,
) com.HRESULT {
    _ = sender;
    const self = p.pane orelse return com.S_OK;
    const raw: ?u32 = if (args) |a| a.kind() else null;
    const action = self.process_restarts.decide(viewer_process.kindFrom(raw), std.time.milliTimestamp());
    log.warn("viewer pane {s}: process failed (kind={?d}) -> {s}", .{ self.paneId(), raw, @tagName(action) });
    switch (action) {
        .ignore => return com.S_OK,
        // Only slow (T3147): the page is alive and keeps its content, so it
        // must not be marked unloaded - that would send the next render
        // through a full load of a page that never died.
        .wait => {
            self.process_hang_reports +|= 1;
            const hwnd = self.hwnd orelse return com.S_OK;
            _ = w32.PostMessageW(hwnd, WM_APP_VIEWER_PROCESS_FAILED, @intFromEnum(action), 0);
            return com.S_OK;
        },
        else => {},
    }
    // Every later render must go through a full load, not into a dead page.
    self.page_loaded = false;
    const hwnd = self.hwnd orelse return com.S_OK;
    _ = w32.PostMessageW(hwnd, WM_APP_VIEWER_PROCESS_FAILED, @intFromEnum(action), 0);
    return com.S_OK;
}

/// Act on a `ProcessFailed` from the message loop (T3107).
fn handleProcessFailed(self: *ViewerPane, action: viewer_process.Action) void {
    switch (action) {
        .ignore => {},
        .wait => self.startHangCheck(),
        .reload => {
            // Hidden (T3146): a new renderer now would re-commit the memory
            // the kill just reclaimed for a page nobody can see. `setVisible`
            // pays it on show. A page rendering for an opening card counts as
            // seen.
            if (!self.process_reload_gate.failed(self.visible or self.render_hidden)) {
                log.info("viewer pane {s}: dead renderer reload deferred until shown (T3146)", .{self.paneId()});
                return;
            }
            _ = self.reloadDeadPage();
        },
        // A page past its restart cap, or a controller whose browser is gone:
        // close the controller (its view is dead or a crash loop) so the
        // pane's error card shows instead of a blank.
        .capped => self.dropController(.page_keeps_crashing),
        .restart_browser => self.restartBrowser(),
        .browser_gone => {
            self.dropController(.browser_process_exited);
            // This pane gives up, but the next viewer the user opens must not
            // be handed the dead environment (T3115).
            self.forgetDeadEnvironment();
        },
    }
}

/// A page was reported unresponsive (T3147): ask it to run a no-op script and
/// give it `hang_reload_ms` to do so. A slow page answers and is left alone; a
/// page that never answers is reloaded once, by `hangGraceOver`.
fn startHangCheck(self: *ViewerPane) void {
    if (!self.hang_watch.reported()) return;
    const hwnd = self.hwnd orelse return;
    log.info("viewer pane {s}: page unresponsive; waiting {d} ms for it to answer (T3147)", .{ self.paneId(), self.hang_grace_ms });
    _ = w32.SetTimer(hwnd, hang_timer_id, self.hang_grace_ms, null);
    const c = self.controller orelse return;
    const p = self.pending orelse return;
    const web = c.coreWebView() orelse return;
    defer web.release();
    const handler = HangPingHandler.create(p.alloc, p) catch return;
    p.refs += 1;
    defer handler.release();
    _ = web.executeScript(std.unicode.utf8ToUtf16LeStringLiteral("0"), @ptrCast(handler));
}

/// `ExecuteScript("0")` for `startHangCheck`: it completes only once the
/// page is free to run script again.
const HangPingHandler = com.CallbackOwning(
    iface.IID_ExecuteScriptCompletedHandler,
    onHangPing,
    releasePendingToken,
);

fn onHangPing(p: *Pending, result: com.HRESULT, value: ?[*:0]const u16) com.HRESULT {
    _ = value;
    const self = p.pane orelse return com.S_OK;
    // A failure (the page navigated away underneath it) is no answer; the
    // load that replaced the page clears the watch on its own.
    if (com.failed(result)) return com.S_OK;
    if (self.hang_watch.armed) log.info("viewer pane {s}: unresponsive page answered; left alone (T3147)", .{self.paneId()});
    self.hang_watch.answered();
    return com.S_OK;
}

/// The grace timer fired (T3147). A page that has still not answered is not
/// coming back by itself, and a `Reload` cannot help it: the reload is queued
/// behind the very thread that is stuck (measured on the box - the page never
/// returned). So end its renderer, the way Chrome's "Exit page" does; the
/// `ProcessFailed(render_process_exited)` that follows reloads the page out
/// of the restart budget like any other dead renderer (T3107), card included
/// for a page that keeps dying.
fn hangGraceOver(self: *ViewerPane) void {
    if (!self.hang_watch.due()) return;
    log.warn("viewer pane {s}: page still unresponsive after {d} ms; ending its renderer (T3147)", .{ self.paneId(), self.hang_grace_ms });
    self.hang_kills +|= 1;
    const c = self.controller orelse return;
    const web = c.coreWebView() orelse return;
    defer web.release();
    if (web.callDevToolsProtocolMethod(
        std.unicode.utf8ToUtf16LeStringLiteral("Page.crash"),
        std.unicode.utf8ToUtf16LeStringLiteral("{}"),
        null,
    )) return;
    // The runtime refused: a reload is the only other lever left.
    log.warn("viewer pane {s}: could not end the stuck renderer; reloading instead", .{self.paneId()});
    self.page_loaded = false;
    _ = self.reloadDeadPage();
}

/// Load the page again after its renderer died (T3107). True when the reload
/// was issued.
fn reloadDeadPage(self: *ViewerPane) bool {
    const c = self.controller orelse return false;
    const web = c.coreWebView() orelse return false;
    defer web.release();
    self.wakeForWork(web);
    // `Reload` rather than `applyNavigation`: it reloads the document the pane
    // is actually on (a website the user navigated to, not the one it opened
    // with), and a template's `NavigationCompleted` re-renders the file into
    // it exactly as the reload button does.
    self.process_reloads +|= 1;
    if (!web.reload()) {
        log.warn("Reload after a dead renderer failed for this pane", .{});
        return false;
    }
    return true;
}

/// Let go of an environment whose browser process exited, and tell the host
/// so it is recreated for whoever asks next (T3115).
fn forgetDeadEnvironment(self: *ViewerPane) void {
    if (self.env) |e| {
        e.release();
        self.env = null;
    }
    if (self.webview_host) |h| _ = h.forgetDead(self.env_generation);
}

/// The browser process exited (T3115): the controller and the environment
/// died with it. Rebuild this pane's web view in place, on a fresh
/// environment, the way a re-host (T4099) does: the pane's chrome, file and
/// state stay, and the page loads again at the address it was showing. Every
/// pane on the dead browser lands here; the first to tell the host drops the
/// shared environment, and the rest queue behind the one it is recreating.
/// Session history and the scroll offset belong to the dead page and do not
/// come along - there is no live page left to ask.
fn restartBrowser(self: *ViewerPane) void {
    if (self.state != .ready) return;
    const host = self.webview_host orelse return self.dropController(.browser_process_exited);
    const p = self.pending orelse return self.dropController(.browser_process_exited);
    const alloc = p.alloc;
    if (!self.mode.usesTemplate() and !(self.mode == .html and self.html_fallback)) {
        if (self.rehost_url) |u| alloc.free(u);
        self.rehost_url = self.currentSource(alloc);
    }
    self.rehost_scroll = null;
    self.rehost_pending = false;
    log.warn("viewer pane {s}: browser process exited; rebuilding on a new environment url={s} (T3115)", .{
        self.paneId(), self.rehost_url orelse "-",
    });
    self.releaseWebView(alloc);
    self.forgetDeadEnvironment();
    self.state = .idle;
    self.page_loaded = false;
    self.failure = null;
    self.browser_restarts +|= 1;
    self.start(alloc, host);
}

fn dropController(self: *ViewerPane, reason: webview2.Failure) void {
    if (self.controller) |c| {
        c.close();
        c.release();
        self.controller = null;
    }
    self.dropCompPage();
    self.fail(reason);
}

// -------------------------------------------------------------------------
// Re-hosting when a screen reader starts or stops (T4099)
// -------------------------------------------------------------------------

/// The hosting `choose` gives a web view made right now (T4092).
fn currentHosting(knob: bool) viewer_comp.Hosting {
    return viewer_comp.choose(knob, viewer_uia_host.screenReaderActive(viewer_comp.screenReaderForced()));
}

/// A system setting changed (the window's `WM_SETTINGCHANGE`, forwarded by
/// `Window.forwardToPanes`). When a screen reader started or stopped since
/// this pane's web view was made, the page is on the wrong path: a
/// composition page reads as EMPTY to a screen reader (T4080), and a
/// child-window page lags the divider for nobody's benefit. Rebuild it on
/// the right one, at the address and scroll offset it has now.
///
/// Asked on every setting change rather than only `SPI_SETSCREENREADER`:
/// the read is one `SystemParametersInfoW`, and a missed wparam would leave
/// a silent page. A pane still being created checks again in `adoptController`;
/// hidden pages are rebuilt too, so they are right when shown.
pub fn recheckHosting(self: *ViewerPane) void {
    const chosen = self.hosting orelse return;
    if (self.state != .ready or self.rehost_pending) return;
    const now = currentHosting(viewer_comp.enabled());
    if (!viewer_comp.needsRehost(chosen, now)) return;
    log.info("viewer pane {s}: hosting {s} -> {s}; re-hosting the page (T4099)", .{
        self.paneId(), @tagName(chosen), @tagName(now),
    });
    self.rehost_pending = true;
    if (self.readScrollForRehost()) return;
    // No page to ask: rebuild now (not under any web view callback here).
    self.rehost();
}

/// `ExecuteScript(scroll_read_js)`, whose completion posts the rebuild.
const RehostScrollReadHandler = com.CallbackOwning(
    iface.IID_ExecuteScriptCompletedHandler,
    onRehostScrollRead,
    releasePendingToken,
);

/// Ask the page where it is scrolled to. False when it cannot be asked.
fn readScrollForRehost(self: *ViewerPane) bool {
    if (!self.page_loaded) return false;
    const c = self.controller orelse return false;
    const p = self.pending orelse return false;
    const web = c.coreWebView() orelse return false;
    defer web.release();
    const handler = RehostScrollReadHandler.create(p.alloc, p) catch return false;
    p.refs += 1;
    defer handler.release();
    const js = std.unicode.utf8ToUtf16LeStringLiteral(viewer_comp.scroll_read_js);
    return web.executeScript(js, @ptrCast(handler));
}

/// A script result as UTF-8, in `buf`; empty when there is none or it does
/// not fit (a scroll offset is a dozen bytes).
fn scriptResult(buf: []u8, value: ?[*:0]const u16) []const u8 {
    const v = value orelse return "";
    const wide = std.mem.span(v);
    var n: usize = 0;
    var it = std.unicode.Utf16LeIterator.init(wide);
    while (it.nextCodepoint() catch return "") |cp| {
        const len = std.unicode.utf8CodepointSequenceLength(cp) catch return "";
        if (n + len > buf.len) return "";
        n += std.unicode.utf8Encode(cp, buf[n..]) catch return "";
    }
    return buf[0..n];
}

fn onRehostScrollRead(p: *Pending, result: com.HRESULT, value: ?[*:0]const u16) com.HRESULT {
    const self = p.pane orelse return com.S_OK;
    var buf: [128]u8 = undefined;
    const text = if (com.failed(result)) "" else scriptResult(&buf, value);
    self.rehost_scroll = viewer_comp.parseScroll(text);
    self.postRehost();
    return com.S_OK;
}

/// Never tear down a controller under its own `Invoke`.
fn postRehost(self: *ViewerPane) void {
    self.rehost_pending = if (self.hwnd) |h| w32.PostMessageW(h, WM_APP_VIEWER_REHOST, 0, 0) != 0 else false;
}

/// Rebuild the web view on the hosting `choose` gives now (T4099): note the
/// address the page is showing, release the web view, and `start` again. The
/// pane's chrome, file and state stay; the page reloads at that address and
/// `restoreRehostScroll` puts it back where it was. Session history (back /
/// forward) belongs to the old web view and does not come along.
fn rehost(self: *ViewerPane) void {
    self.rehost_pending = false;
    const chosen = self.hosting orelse return;
    // Closed, failed or already rebuilding since the ask.
    if (self.state != .ready) return;
    const now = currentHosting(viewer_comp.enabled());
    if (!viewer_comp.needsRehost(chosen, now)) {
        // The screen reader went away again before the read came back.
        self.rehost_scroll = null;
        log.info("viewer pane {s}: hosting is {s} again; no re-host (T4099)", .{ self.paneId(), @tagName(chosen) });
        return;
    }
    self.rebuildController(now);
}

/// A null choice forces HWND after a failed composition attach (T4633).
fn rebuildController(self: *ViewerPane, choice: ?viewer_comp.Hosting) void {
    const host = self.webview_host orelse return;
    const p = self.pending orelse return;
    const alloc = p.alloc;
    // The address a template page shows is the template: its content comes
    // from the file again. Anything else goes back to where it is now.
    if (!self.mode.usesTemplate() and !(self.mode == .html and self.html_fallback)) {
        if (self.rehost_url) |u| alloc.free(u);
        self.rehost_url = self.currentSource(alloc);
    }
    const s = self.rehost_scroll orelse viewer_comp.Scroll{};
    log.info("viewer pane {s}: re-hosting as {s} url={s} scroll={d},{d} (T4099)", .{
        self.paneId(), if (choice) |now| @tagName(now) else "window_fallback", self.rehost_url orelse "-", s.x, s.y,
    });
    self.releaseWebView(alloc);
    self.state = .idle;
    self.page_loaded = false;
    self.failure = null;
    self.rehost_pending = false;
    if (choice != null) return self.start(alloc, host);
    // The old token is detached. One new pane ref; startHwndController
    // adds the callback ref, dropping it on a refused create.
    const fresh = alloc.create(Pending) catch return self.fail(.environment_unavailable);
    fresh.* = .{ .pane = self, .refs = 1, .alloc = alloc };
    self.pending = fresh;
    self.startHwndController(fresh);
}

/// The address the web view is showing (`get_Source`), owned. Null for
/// none, or a blank page, which `applyNavigation`'s own choice beats.
fn currentSource(self: *ViewerPane, alloc: Allocator) ?[]u8 {
    const c = self.controller orelse return null;
    const web = c.coreWebView() orelse return null;
    defer web.release();
    const raw = web.sourceRaw() orelse return null;
    defer w32.CoTaskMemFree(@ptrCast(raw));
    const utf8 = std.unicode.utf16LeToUtf8Alloc(alloc, std.mem.span(raw)) catch return null;
    if (utf8.len == 0 or std.mem.eql(u8, utf8, "about:blank") or utf8.len >= location_cap) {
        alloc.free(utf8);
        return null;
    }
    return utf8;
}

/// Put a re-hosted page back at its scroll offset (T4099), once its rebuilt
/// web view has loaded.
const RehostScrollRestoredHandler = com.CallbackOwning(
    iface.IID_ExecuteScriptCompletedHandler,
    onRehostScrollRestored,
    releasePendingToken,
);

fn restoreRehostScroll(self: *ViewerPane) void {
    const s = self.rehost_scroll orelse return;
    self.rehost_scroll = null;
    const c = self.controller orelse return;
    const p = self.pending orelse return;
    const web = c.coreWebView() orelse return;
    defer web.release();
    var buf: [512]u8 = undefined;
    const js = viewer_comp.scrollRestoreJs(&buf, s) catch return;
    var wide: [512:0]u16 = undefined;
    const len = std.unicode.utf8ToUtf16Le(&wide, js) catch return;
    wide[len] = 0;
    const handler = RehostScrollRestoredHandler.create(p.alloc, p) catch return;
    p.refs += 1;
    defer handler.release();
    log.info("viewer pane {s}: re-hosted page loaded; scrolling back to {d},{d} (T4099)", .{ self.paneId(), s.x, s.y });
    if (!web.executeScript(wide[0..len :0].ptr, @ptrCast(handler)))
        log.warn("viewer pane {s}: the scroll restore could not be run (T4099)", .{self.paneId()});
}

fn onRehostScrollRestored(p: *Pending, result: com.HRESULT, value: ?[*:0]const u16) com.HRESULT {
    const self = p.pane orelse return com.S_OK;
    var buf: [128]u8 = undefined;
    const text = if (com.failed(result)) "" else scriptResult(&buf, value);
    log.info("viewer pane {s}: re-hosted page is at {s} (T4099)", .{ self.paneId(), if (text.len > 0) text else "?" });
    return com.S_OK;
}

/// `ICoreWebView2DocumentTitleChangedEventHandler`: a website naming itself.
const DocumentTitleChangedHandler = com.CallbackOwning(
    iface.IID_DocumentTitleChangedHandler,
    onDocumentTitleChanged,
    releasePendingToken,
);

/// Subscribe to `document.title`. Registered for EVERY pane, file panes
/// included, for the reason the resource interception is: a file pane becomes a
/// web pane the moment the user types an address, and a subscription installed
/// only for the starting mode would be dead by then (Mac observes `\.title` on
/// every viewer for exactly this).
fn subscribeDocumentTitle(self: *ViewerPane) void {
    std.debug.assert(self.title_handler == null);
    const c = self.controller orelse return;
    const p = self.pending orelse return;
    const web = c.coreWebView() orelse return;
    defer web.release();

    const handler = DocumentTitleChangedHandler.create(p.alloc, p) catch return;
    p.refs += 1;
    if (!web.addDocumentTitleChanged(@ptrCast(handler))) {
        log.warn("add_DocumentTitleChanged failed; this pane keeps its location as its name", .{});
        handler.release(); // takes the borrowed token reference with it
        return;
    }
    self.title_handler = handler;
}

fn onDocumentTitleChanged(
    p: *Pending,
    sender: ?*iface.ICoreWebView2,
    args: ?*anyopaque,
) com.HRESULT {
    _ = args; // the event carries no payload; the title is read off the sender
    const self = p.pane orelse return com.S_OK;
    const web = sender orelse return com.S_OK;

    const raw = web.documentTitleRaw() orelse return com.S_OK;
    // The runtime allocated it on the COM heap; we free it on ours.
    defer w32.CoTaskMemFree(@ptrCast(raw));
    const wide = std.mem.span(raw);
    const utf8: ?[]u8 = if (wide.len == 0) null else std.unicode.utf16LeToUtf8Alloc(p.alloc, wide) catch return com.S_OK;
    defer if (utf8) |u| p.alloc.free(u);

    // The header's name for a live page, a local one included (T4275);
    // a template page's `<title>` names the renderer, so it never counts.
    self.setPageTitle(if (self.mode.isLivePage()) utf8 else null);

    // A file's name is its basename, not its page's `<title>` — the bundled
    // template supplies that, and it names the renderer rather than the
    // document. Mac guards the identical observer with `isWebURL`.
    if (self.mode.isFile()) return com.S_OK;
    // An empty title is what a page has before it declares one. Falling back to
    // the location keeps the pane named rather than blanking a tab mid-load.
    const u = utf8 orelse return com.S_OK;
    self.setTitle(p.alloc, u) catch {};
    return com.S_OK;
}

/// A live page's own `<title>` for its pane header (T4275), or null - none
/// declared yet, or a template page.
pub fn pageTitle(self: *const ViewerPane) ?[]const u8 {
    if (self.page_title_len == 0) return null;
    return self.page_title_buf[0..self.page_title_len];
}

fn setPageTitle(self: *ViewerPane, value: ?[]const u8) void {
    const v = std.mem.trim(u8, value orelse "", " \t\r\n");
    // Cut at a code point boundary, never mid-sequence.
    var n: usize = @min(v.len, self.page_title_buf.len);
    while (n > 0 and n < v.len and (v[n] & 0xC0) == 0x80) n -= 1;
    if (n == self.page_title_len and std.mem.eql(u8, self.page_title_buf[0..n], v[0..n])) return;
    @memcpy(self.page_title_buf[0..n], v[0..n]);
    self.page_title_len = @intCast(n);
    self.notifyHeader();
}

/// The page's icon is gone (a template page, a page without one, teardown).
fn clearFavicon(self: *ViewerPane) void {
    if (self.favicon) |b| _ = w32.DeleteObject(b);
    self.favicon = null;
    self.favicon_px = 0;
}

/// Tell the owning window this pane's header reads differently (T4275). A
/// no-op for a pane not in a split tree yet, as `notifyTitle` is.
fn notifyHeader(self: *ViewerPane) void {
    const pv = self.pane_view orelse return;
    self.parent_window.onPaneHeaderChanged(pv);
}

/// `ICoreWebView2FaviconChangedEventHandler` (T4275): the page's icon moved.
const FaviconChangedHandler = com.CallbackOwning(
    iface.IID_FaviconChangedHandler,
    onFaviconChanged,
    releasePendingToken,
);

/// `ICoreWebView2GetFaviconCompletedHandler` (T4275): one-shot, created per
/// `GetFavicon`, holding a reference on the pane's token like every hop.
const GetFaviconCompletedHandler = com.CallbackOwning(
    iface.IID_GetFaviconCompletedHandler,
    onGetFaviconCompleted,
    releasePendingToken,
);

/// Subscribe to the page's favicon (T4275, Mac `refreshPageIdentity`). The
/// runtime finds the icon itself - the first `<link rel=icon>`, else a
/// website's `/favicon.ico` - and fetches it once per page, which is the Mac's
/// rule; we only ask for its bytes when it changes. Registered for every pane
/// for `subscribeDocumentTitle`'s reason.
fn subscribeFavicon(self: *ViewerPane) void {
    std.debug.assert(self.favicon_handler == null);
    const c = self.controller orelse return;
    const p = self.pending orelse return;
    const web = c.coreWebView() orelse return;
    defer web.release();
    const v15 = web.queryV15() orelse {
        log.info("viewer pane {s}: runtime has no ICoreWebView2_15; the header keeps the kind glyph", .{self.paneId()});
        return;
    };
    defer v15.release();

    const handler = FaviconChangedHandler.create(p.alloc, p) catch return;
    p.refs += 1;
    if (!v15.addFaviconChanged(@ptrCast(handler))) {
        log.warn("add_FaviconChanged failed; the header keeps the kind glyph", .{});
        handler.release();
        return;
    }
    self.favicon_handler = handler;
}

fn onFaviconChanged(
    p: *Pending,
    sender: ?*iface.ICoreWebView2,
    args: ?*anyopaque,
) com.HRESULT {
    _ = args;
    const self = p.pane orelse return com.S_OK;
    const web = sender orelse return com.S_OK;
    const v15 = web.queryV15() orelse return com.S_OK;
    defer v15.release();

    var has_icon = false;
    if (v15.faviconUriRaw()) |raw| {
        defer w32.CoTaskMemFree(@ptrCast(raw));
        has_icon = std.mem.span(raw).len > 0;
    }
    if (!self.mode.isLivePage() or !has_icon) {
        if (self.favicon != null) {
            self.clearFavicon();
            self.notifyHeader();
        }
        return com.S_OK;
    }
    const handler = GetFaviconCompletedHandler.create(p.alloc, p) catch return com.S_OK;
    p.refs += 1;
    if (!v15.getFavicon(.png, @ptrCast(handler))) {
        log.warn("viewer pane {s}: GetFavicon refused; the header keeps what it has", .{self.paneId()});
    }
    // The runtime holds its own reference until it answers.
    handler.release();
    return com.S_OK;
}

fn onGetFaviconCompleted(p: *Pending, result: com.HRESULT, stream: ?*anyopaque) com.HRESULT {
    const self = p.pane orelse return com.S_OK;
    if (com.failed(result)) {
        log.debug("viewer pane {s}: GetFavicon hr=0x{X:0>8}", .{ self.paneId(), @as(u32, @bitCast(result)) });
        return com.S_OK;
    }
    // Navigated to a template page while the bytes were on their way.
    if (!self.mode.isLivePage()) return com.S_OK;
    const st = stream orelse return com.S_OK;
    const scale = self.parent_window.scale;
    const px: i32 = @max(8, @as(i32, @intFromFloat(@round(14 * scale))));
    const dib = gdiplus_decode.decodeIcon(st, px, 3 * scale) orelse {
        log.info("viewer pane {s}: favicon would not decode; the header keeps the kind glyph", .{self.paneId()});
        return com.S_OK;
    };
    self.clearFavicon();
    self.favicon = dib;
    self.favicon_px = px;
    log.info("viewer pane {s}: favicon {d}px", .{ self.paneId(), px });
    self.notifyHeader();
    return com.S_OK;
}

// -------------------------------------------------------------------------
// Navigation chrome (T159)
// -------------------------------------------------------------------------

/// Put the caret in the address field with the whole address selected — the
/// keyboard entry point (Mac's `focusAddressBar`). Returns false when this
/// pane has no bar to focus.
pub fn focusAddressBar(self: *ViewerPane) bool {
    const nav = self.nav orelse return false;
    nav.focusAddress();
    return true;
}

/// What the address field should read for where the pane is now, pushed to
/// the bar (which ignores it while the user is typing).
fn pushAddress(self: *ViewerPane) void {
    const nav = self.nav orelse return;
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    nav.setAddress(viewer_nav.addressText(&buf, self.location));
    // Every location change lands here, after `mode` and `file_path` have
    // moved, so the Reveal button follows the address bar for free.
    self.pushRevealFile();
}

/// The file the Reveal in File Explorer button would show, or null when the
/// pane is showing no local file (a website, a diff, a blank page). Derived
/// from the CURRENT mode, so it follows navigation (T1802, Mac's `fileURL`).
pub fn revealFile(self: *const ViewerPane) ?[]const u8 {
    if (!self.mode.isFile()) return null;
    return self.file_path;
}

/// Mirror `revealFile` to the bar. A change of presence re-lays the strip;
/// moving between two files only re-labels, which the bar does itself.
///
/// The log line is the acceptance script's oracle: native owner-painted chrome
/// on the background test desktop cannot be screenshotted.
fn pushRevealFile(self: *ViewerPane) void {
    const nav = self.nav orelse return;
    const file = self.revealFile();
    const moved_shape = nav.setRevealFile(file);
    if (moved_shape or file != null) {
        log.info("viewer reveal pane={s} button={s} file={s}", .{
            self.paneId(),
            if (file != null) "shown" else "hidden",
            file orelse "<none>",
        });
    }
    if (moved_shape) self.syncBounds();
}

/// The nav bar's Reveal button: show the file this pane is displaying in File
/// Explorer, selected — or, when it has since been deleted, the nearest folder
/// that survives. The same path the link menu's "Reveal in File Explorer"
/// takes, so the two cannot drift.
pub fn revealFileInExplorer(self: *ViewerPane) void {
    const file = self.revealFile() orelse return;
    const p = self.pending orelse return;
    self.revealInExplorer(p.alloc, file);
}

/// Reveal `path` in File Explorer: selected when it exists, else its nearest
/// surviving ancestor folder opened (T1802; `banner_link.revealTarget`).
pub fn revealInExplorer(self: *ViewerPane, alloc: Allocator, path: []const u8) void {
    const target = banner_link.revealTarget(path, &banner_link.pathExists);
    // The test seam: a lane must never reach the shell, so what Explorer
    // WOULD have been asked for is recorded instead — with the fallback
    // resolved, which is the half worth asserting.
    if (link_sink) |s| return switch (target) {
        .select => |f| s.append("reveal", f),
        .open_folder => |d| s.append("reveal-folder", d),
    };
    var arg_buf: [std.fs.max_path_bytes + 16]u8 = undefined;
    const args = banner_link.revealArgs(&arg_buf, target) orelse return;
    log.info("viewer reveal pane={s} explorer {s}", .{ self.paneId(), args });
    self.shellExecuteArgs(alloc, "explorer.exe", args);
}

/// History state from `HistoryChanged`, mirrored to the bar's buttons.
fn pushHistory(self: *ViewerPane) void {
    const nav = self.nav orelse return;
    nav.setHistory(self.can_go_back, self.can_go_forward);
}

/// The contents toggle's presence AND what it would say (T639). One place, so
/// the toggle's tooltip cannot fall behind the card it opens: every site that
/// changes the card's layout goes through here, and `toc_open` and the pane's
/// mode are read here rather than passed in.
fn pushContentsButton(self: *ViewerPane, show: bool) void {
    const nav = self.nav orelse return;
    nav.setContentsButton(show, self.toc_open, self.mode == .diff);
}

/// Where the Home button would go, mirrored to the bar so its tooltip can name
/// the destination (T639, Mac's `"Home \u{2014} back to \(homeLocation)"`). The
/// pane owns `home_location`, and it is set in two places: seeded by the first
/// `navigate`, then overridden by a restore's recorded home.
fn pushHome(self: *ViewerPane) void {
    const nav = self.nav orelse return;
    nav.setHome(self.home_location);
}

// -------------------------------------------------------------------------
// The nav bar's diff controls (T817)
// -------------------------------------------------------------------------

/// The layout this pane's diff renders in: the pane's own choice once it has
/// one, else the persisted preference. Read through here rather than off the
/// field so the seeding happens exactly once, at the first place that asks.
fn diffStyle(self: *ViewerPane, alloc: Allocator) viewer_diff.Style {
    if (self.diff_style) |s| return s;
    const s = viewer_prefs.loadDiffStyle(alloc);
    self.diff_style = s;
    return s;
}

/// Whether the bar shows the three diff controls, and which layout the toggle
/// paints. A change of PRESENCE re-lays the strip (three buttons arrive or
/// leave), which is why this drives a bounds sync on exactly that — the same
/// contract `pushRevealFile` has with `setRevealFile`.
fn pushDiffControls(self: *ViewerPane) void {
    const nav = self.nav orelse return;
    const diff = self.mode == .diff;
    // Reading the preference needs an allocator, and taking the controls AWAY
    // must not depend on having one: a pane torn down far enough to have lost
    // its `pending` still has to stop showing three buttons that do nothing.
    const split = split: {
        if (!diff) break :split false;
        if (self.pending) |p| break :split self.diffStyle(p.alloc) == .split;
        break :split (self.diff_style orelse .unified) == .split;
    };
    if (nav.setDiffControls(diff, split)) self.syncBounds();
}

/// The layout toggle: flip the pane's diff between unified and side by side,
/// remember the choice for every future diff pane, and tell the page.
///
/// The preference is written even when the page cannot be told (a diff still
/// loading): the reader pressed the button, so the answer to "what layout do
/// you read diffs in" has changed whether or not this pane could act on it,
/// and the load that follows renders in the new one.
pub fn toggleDiffStyle(self: *ViewerPane) void {
    if (self.mode != .diff) return;
    const p = self.pending orelse return;
    const next = self.diffStyle(p.alloc).next();
    self.diff_style = next;
    viewer_prefs.saveDiffStyle(p.alloc, next);
    log.info("viewer diff pane={s} style={s}", .{ self.paneId(), next.wire() });
    self.pushDiffControls();
    if (!self.page_loaded) return;
    const js = viewer_diff.setDiffStyleCall(p.alloc, next) catch return;
    defer p.alloc.free(js);
    self.executeScript(p.alloc, js);
}

/// Step to the next / previous change (Mac's `goToNextChange`).
///
/// Inside the open file this is a hunk jump, done page-side because only the
/// page knows where the hunks landed. A step past the last one comes back as
/// `diffNavOverflow`, which rolls the pane into the adjacent FILE — that is
/// what "next change" means across a diff of many files.
pub fn diffNav(self: *ViewerPane, forward: bool) void {
    if (self.mode != .diff) return;
    const p = self.pending orelse return;
    // Nothing open yet: the first change is the first file's, so the button
    // opens it rather than doing nothing at all.
    if (self.diff_file == null) {
        self.openDiffFile(p.alloc, 0, if (forward) "first" else "last");
        return;
    }
    if (!self.page_loaded) return;
    const js = viewer_diff.diffNavCall(p.alloc, forward) catch return;
    defer p.alloc.free(js);
    self.executeScript(p.alloc, js);
}

/// The page ran out of changes in `forward`: move to the adjacent file and
/// enter it at the end the reader is arriving from, so walking a diff backwards
/// reads in reverse instead of skipping to each file's top.
///
/// The walk is over the SIDE PANEL's file rows, not the probe's list, so it
/// follows what the reader can see: a folder they clicked shut is not somewhere
/// "next change" should land them (Mac walks `visibleFiles` for the same
/// reason). A pane with no tree yet falls back to the probe's own order.
fn diffNavOverflow(self: *ViewerPane, alloc: Allocator, forward: bool) void {
    if (self.mode != .diff) return;
    const probe = if (self.diff_probe) |*p| p else return;
    const current = self.diff_file orelse return;

    const scroll_to: []const u8 = if (forward) "first" else "last";
    if (self.diff_tree) |tree| {
        // Off the end of the diff is a no-op, not a wrap: the reader asked for
        // the next change, and there is not one.
        const at = file_tree.adjacentFile(tree.rows, current, forward) orelse return;
        self.openDiffFile(alloc, at, scroll_to);
        return;
    }

    for (probe.files.items, 0..) |f, i| {
        if (!std.mem.eql(u8, f.path, current)) continue;
        if (forward) {
            if (i + 1 < probe.files.items.len) self.openDiffFile(alloc, i + 1, scroll_to);
        } else if (i > 0) {
            self.openDiffFile(alloc, i - 1, scroll_to);
        }
        return;
    }
}

/// The bar's back button: one entry back in the view's own history. The
/// runtime treats a back with nowhere to go as a no-op, same as Mac's
/// `webView.goBack()`.
pub fn goBack(self: *ViewerPane) void {
    const c = self.controller orelse return;
    const web = c.coreWebView() orelse return;
    defer web.release();
    if (!web.goBack()) log.warn("GoBack failed for this pane", .{});
}

pub fn goForward(self: *ViewerPane) void {
    const c = self.controller orelse return;
    const web = c.coreWebView() orelse return;
    defer web.release();
    if (!web.goForward()) log.warn("GoForward failed for this pane", .{});
}

/// The bar's reload button: a NORMAL browser reload (Mac's `reloadPage` is
/// `webView.reload()`), deliberately not `+reload`'s cache-bypassing refetch
/// — the button is the browser convention, the verb is the agent's tool. A
/// file pane reloads the template, whose NavigationCompleted re-renders the
/// file. A pane with no completed load falls back to a full load.
pub fn reloadFromChrome(self: *ViewerPane) void {
    if (!self.page_loaded) {
        self.reloadContent(.chrome);
        return;
    }
    const c = self.controller orelse return;
    const web = c.coreWebView() orelse return;
    defer web.release();
    if (!web.reload()) log.warn("Reload failed for this pane", .{});
}

/// The bar's home button: return to the location this pane was opened with.
pub fn goHome(self: *ViewerPane) void {
    const p = self.pending orelse return;
    const home = self.home_location orelse return;
    // `navigate` frees and replaces `location`/`home_location` strings; the
    // home it is being handed must not alias the field it frees.
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    if (home.len > buf.len) return;
    @memcpy(buf[0..home.len], home);
    self.navigate(p.alloc, buf[0..home.len]) catch {};
}

/// Submit from the address field (the main loop routes Enter here via the
/// bar). Mac's `navigate(to:)`: trim, classify, complete — plus the tilde
/// expansion the pure module cannot do, since `~` needs a home directory.
pub fn navigateFromAddress(self: *ViewerPane, input: []const u8) void {
    const p = self.pending orelse return;
    var resolve_buf: [viewer_nav.max_address]u8 = undefined;
    const resolved = viewer_nav.resolveInput(&resolve_buf, input) orelse return;

    var tilde_buf: [std.fs.max_path_bytes]u8 = undefined;
    const target: []const u8 = expand: {
        if (view_arg.tildeRemainder(resolved)) |rem| {
            var home_buf: [std.fs.max_path_bytes]u8 = undefined;
            const home: ?[]const u8 = internal_os.home(&home_buf) catch null;
            if (home) |hm| {
                const rel = std.mem.trimLeft(u8, rem, "/\\");
                const joined = std.fmt.bufPrint(&tilde_buf, "{s}{s}{s}", .{
                    hm,
                    if (rel.len > 0) "\\" else "",
                    rel,
                }) catch break :expand resolved;
                break :expand joined;
            }
        }
        break :expand resolved;
    };

    self.navigate(p.alloc, target) catch return;
    // Submitting hands keyboard focus to the page, the way a browser omnibox
    // does — and it genuinely moves focus off the EDIT, so a later click back
    // into the field is a focus change that re-selects the address.
    if (self.controller) |c| _ = c.moveFocus(.programmatic);
}

/// Escape while editing the address: throw the edit away, put the pane's
/// real location back in the field, and hand focus to the page (Mac's
/// `cancelAddressEditing`).
pub fn cancelAddressEdit(self: *ViewerPane) void {
    if (self.nav) |nav| {
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        nav.forceAddress(viewer_nav.addressText(&buf, self.location));
    }
    if (self.controller) |c| _ = c.moveFocus(.programmatic);
}

/// `ICoreWebView2SourceChangedEventHandler`: the view's Source moved — a
/// typed address, an in-page link, or a history walk.
const SourceChangedHandler = com.CallbackOwning(
    iface.IID_SourceChangedHandler,
    onSourceChanged,
    releasePendingToken,
);

/// `ICoreWebView2HistoryChangedEventHandler`: the back/forward list changed.
const HistoryChangedHandler = com.CallbackOwning(
    iface.IID_HistoryChangedHandler,
    onHistoryChanged,
    releasePendingToken,
);

fn onSourceChanged(
    p: *Pending,
    sender: ?*iface.ICoreWebView2,
    args: ?*anyopaque,
) com.HRESULT {
    _ = args; // only carries IsNewDocument; the source is read off the sender
    const self = p.pane orelse return com.S_OK;
    const web = sender orelse return com.S_OK;
    const raw = web.sourceRaw() orelse return com.S_OK;
    defer w32.CoTaskMemFree(@ptrCast(raw));
    const utf8 = std.unicode.utf16LeToUtf8Alloc(p.alloc, std.mem.span(raw)) catch return com.S_OK;
    defer p.alloc.free(utf8);
    log.debug("source changed: {s}", .{utf8});
    self.syncCommitted(p.alloc, utf8);
    return com.S_OK;
}

fn onHistoryChanged(
    p: *Pending,
    sender: ?*iface.ICoreWebView2,
    args: ?*anyopaque,
) com.HRESULT {
    _ = args; // no payload; CanGoBack/CanGoForward are read off the sender
    const self = p.pane orelse return com.S_OK;
    const web = sender orelse return com.S_OK;
    self.can_go_back = web.canGoBack() orelse false;
    self.can_go_forward = web.canGoForward() orelse false;
    self.pushHistory();
    return com.S_OK;
}

/// Reconcile the pane's mode with whatever the web view actually committed —
/// Mac's `syncMode(toCommitted:)`, and the thing that makes Back work across
/// a mode switch: a user who types a URL into a file viewer and presses Back
/// lands on the TEMPLATE page again, and the pane must go back to rendering
/// the file rather than sitting in web mode over a blank template.
fn syncCommitted(self: *ViewerPane, alloc: Allocator, src: []const u8) void {
    // The page host is tested FIRST, ahead of the generic "https means the
    // web" branch below (T601). A rendered `.html` file commits an `https://`
    // URL of its own, so without this an html pane would flip itself into web
    // mode on its own very first commit — losing its file, its watcher and its
    // title to a navigation it did not make.
    if (content.isPageOrigin(src)) {
        self.syncCommittedPage(alloc, src);
        return;
    }
    if (std.mem.eql(u8, src, content.page_url)) {
        // The template is back on screen. If the pane already knows it is a
        // TEMPLATE pane, this is the initial load (or a same-file reload) and
        // `navigate` said everything already. An html pane landing here is
        // walking BACK onto the markdown document behind it, which is a real
        // mode change and does need the work below.
        if (self.mode.usesTemplate()) return;
        const floc = self.file_location orelse return;
        self.setMode(content.modeFor(floc));
        self.pushDiffControls();
        self.page_loaded = false;
        if (alloc.dupeZ(u8, floc)) |dup| {
            if (self.location) |l| alloc.free(l);
            self.location = dup;
        } else |_| {}
        if (self.file_path) |old| alloc.free(old);
        self.file_path = null;
        var pbuf: [std.fs.max_path_bytes]u8 = undefined;
        if (content.filePath(&pbuf, floc)) |path| {
            self.file_path = alloc.dupe(u8, path) catch null;
        }
        self.setTitle(alloc, content.initialTitle(self.mode, floc, self.file_path)) catch {};
        self.syncWatcher(alloc);
        // The NavigationCompleted that follows this commit re-renders the
        // file into the fresh template — nothing to do here but wait for it.
    } else if (viewMode(src) == .web) {
        const was_file = self.mode.isFile();
        self.setMode(.web);
        self.pushDiffControls();
        if (alloc.dupeZ(u8, src)) |dup| {
            if (self.location) |l| alloc.free(l);
            self.location = dup;
        } else |_| {}
        if (was_file) {
            // A website is not a rendered document: whatever headings the
            // template last reported are gone with it (nothing will arrive
            // to clear them — the bridge only exists in our template), and
            // there is no file under this pane to watch anymore.
            self.clearHeadings(alloc);
            if (self.file_path) |old| alloc.free(old);
            self.file_path = null;
            // Through `syncWatcher` rather than a bare `watcher.stop()`: with
            // `file_path` already cleared it stops the watch AND cancels a
            // debounce the watcher may have armed on the way out (T400), so
            // an in-page link to a website leaves the document as completely
            // as an address-bar navigation does.
            self.syncWatcher(alloc);
        }
    } else return;

    // Neither destination is a rendered page, so the html grant that may have
    // been in force goes with it (T601). Safe to call here and nowhere else on
    // this path: `mode` is never `.html` by now, so this only ever CLEARS — the
    // pinned grant is never re-derived behind a navigation the page made.
    self.syncHtmlGrant(alloc);

    if (self.pane_view) |pv| pv.parentWindow().app.markLayoutDirty();
    self.pushAddress();
}

/// The web view committed a URL on the PAGE host: a rendered `.html` file
/// (T601), either the one this pane was opened with or another one the page
/// itself navigated to — a link into `docs/`, a Back out of a website, a
/// same-page reload.
///
/// The grant is NOT re-derived here. It was pinned when the pane entered html
/// mode and it stays where it was put: a page that links into a subdirectory
/// must still be able to reach the stylesheet next to its index, and a page
/// that links back up must not find itself outside a root that moved down.
/// What DOES move is the file the pane is looking at — its path, its title, and
/// the file the watcher re-loads on save.
fn syncCommittedPage(self: *ViewerPane, alloc: Allocator, src: []const u8) void {
    const root = self.html_root orelse return;
    var rel_buf: [std.fs.max_path_bytes]u8 = undefined;
    const rel = content.pageRequestPath(&rel_buf, src) orelse return;
    const path = (content.candidateUnder(alloc, root, rel) catch null) orelse {
        // Outside the grant: the handler would have refused to serve it, so
        // there is nothing here to point the pane at.
        log.warn("viewer page committed a URL outside its read grant", .{});
        return;
    };
    defer alloc.free(path);

    // The same file again — a reload, or the initial load `navigate` already
    // described. Re-pointing the watcher and re-titling on every reload would
    // be churn with no change behind it.
    if (self.file_path) |cur| if (content.samePath(cur, path)) return;

    self.setMode(.html);
    self.pushDiffControls();
    if (alloc.dupe(u8, path)) |dup| {
        if (self.file_path) |old| alloc.free(old);
        self.file_path = dup;
    } else |_| {}
    // `location` is the FILESYSTEM path, not the synthetic URL: it is what
    // `+list --json` reports, what the address bar shows, and what the session
    // manifest restores the pane from — and the page host exists only inside
    // this process. Mac normalizes the committed `file://` URL back the same
    // way, for the same reason.
    if (alloc.dupeZ(u8, path)) |dup| {
        if (self.location) |l| alloc.free(l);
        self.location = dup;
    } else |_| {}
    if (content.pageUrlFor(alloc, root, path) catch null) |url| {
        if (self.html_url) |old| alloc.free(old);
        self.html_url = url;
    }
    self.html_fallback = false;
    self.setTitle(alloc, content.initialTitle(.html, path, self.file_path)) catch {};
    // Only the viewed file is watched, on both platforms: an edited sibling
    // stylesheet needs an explicit reload.
    self.syncWatcher(alloc);

    if (self.pane_view) |pv| pv.parentWindow().app.markLayoutDirty();
    self.pushAddress();
}

fn viewMode(src: []const u8) enum { web, other } {
    for ([_][]const u8{ "http://", "https://", "about:" }) |prefix| {
        if (src.len >= prefix.len and std.ascii.eqlIgnoreCase(src[0..prefix.len], prefix)) {
            return .web;
        }
    }
    return .other;
}

/// Register the T159 pair on a freshly adopted controller. Non-fatal, like
/// every other subscription: a pane that fails here has dead back/forward
/// buttons and a stale address on in-page navigation — degraded chrome, not
/// a broken pane.
fn subscribeHistory(self: *ViewerPane) void {
    std.debug.assert(self.source_handler == null);
    std.debug.assert(self.history_handler == null);
    const c = self.controller orelse return;
    const p = self.pending orelse return;
    const web = c.coreWebView() orelse return;
    defer web.release();

    source: {
        const handler = SourceChangedHandler.create(p.alloc, p) catch break :source;
        p.refs += 1;
        if (!web.addSourceChanged(@ptrCast(handler))) {
            log.warn("add_SourceChanged failed; the address bar will go stale", .{});
            handler.release();
            break :source;
        }
        self.source_handler = handler;
    }

    const handler = HistoryChangedHandler.create(p.alloc, p) catch return;
    p.refs += 1;
    if (!web.addHistoryChanged(@ptrCast(handler))) {
        log.warn("add_HistoryChanged failed; back/forward stay disabled", .{});
        handler.release();
        return;
    }
    self.history_handler = handler;
}

fn fail(self: *ViewerPane, reason: webview2.Failure) void {
    self.state = .failed;
    self.failure = reason;
    log.info("viewer pane has no web view: {s}", .{@tagName(reason)});
    // A `git-status:` pane's poll has no page left to feed (T3101 / PA-V30):
    // stop it rather than run git every two seconds behind the error card.
    if (self.hwnd) |h| _ = w32.KillTimer(h, diff_timer_id);
    // A composition-hosted page comes down for the error card (T4084).
    self.placeCompPage();
    // A pane that will never have a web view cannot adopt a popup (T163).
    // Answer NOW rather than at deinit: the opening script is blocked in
    // `window.open()`, and the failed pane may sit on screen with its error
    // card for as long as the user leaves it there.
    if (self.popup) |req| {
        req.release();
        self.popup = null;
    }
    if (self.hwnd) |h| _ = w32.InvalidateRect(h, null, 1);
}

// -------------------------------------------------------------------------
// Painting
// -------------------------------------------------------------------------

/// What the elevated card around this pane shows at its edges (T1851), so the
/// card's antialiased corners are drawn in the colours the pane itself has
/// there rather than the terminal's: the nav bar's band across the top, and
/// the page below it.
pub const CardColors = struct {
    /// The nav bar's band, and its height in pixels from the host's top;
    /// null when no bar is shown.
    head: ?color_math.Rgb,
    head_px: i32,
    /// The band is a material over the glass sheet (T1916), which is how
    /// the nav bar paints itself on a glass pane.
    head_glass: bool = false,
    fill: color_math.Rgb,
};

/// The page's own background once one is up: `viewer.css`'s light/dark body
/// colour for the documents this app renders, and for a website or a loose
/// `.html` file the colour the page itself reported (T1990), the browser's
/// default white until it does. Before a page exists (and over the error
/// card) the host paints `bg`.
pub fn cardColors(self: *const ViewerPane) CardColors {
    var head: ?color_math.Rgb = null;
    var head_px: i32 = 0;
    if (self.nav) |nav| if (self.hwnd) |h| {
        var r: w32.RECT = undefined;
        if (w32.GetClientRect(h, &r) != 0) {
            const width = @max(r.right - r.left, 0);
            head_px = @min(nav_layout.Layout.init(self.scale, width, nav.shown()).bar_h, r.bottom - r.top);
            if (head_px > 0) head = nav.bar_rgb;
        }
    };
    const page: color_math.Rgb = switch (self.mode) {
        .web, .html => self.page_bg orelse .{ .r = 0xFF, .g = 0xFF, .b = 0xFF },
        else => if (self.pageScheme() == .dark)
            .{ .r = 0x0D, .g = 0x11, .b = 0x17 }
        else
            .{ .r = 0xFF, .g = 0xFF, .b = 0xFF },
    };
    return .{
        .head = head,
        .head_px = head_px,
        .head_glass = head != null and self.glass != null,
        // A see-through page shows the sheet, which is the pane background
        // over the desk - the same tint as a terminal's card (T1885).
        .fill = if (self.state == .ready and !self.drawsOnGlass()) page else self.bg,
    };
}

/// Paint the pane's own pixels: the background, plus the error card when there
/// will be no content. Split out from `WM_PAINT` so it can be driven against
/// any DC.
pub fn paint(self: *ViewerPane, hdc: w32.HDC, width: i32, height: i32) void {
    self.paintRect(hdc, width, height, .{ .left = 0, .top = 0, .right = width, .bottom = height });
}

/// `paint`, with the glass sheet laid only over `sheet` (T3041) - the part
/// of the client that is dirty and not under an opaque page. An empty rect
/// lays none of it; off glass the whole client is filled as before.
fn paintRect(self: *ViewerPane, hdc: w32.HDC, width: i32, height: i32, sheet: w32.RECT) void {
    if (!self.paintGlass(hdc, width, height, sheet)) {
        const bg_brush = w32.CreateSolidBrush(w32.RGB(self.bg.r, self.bg.g, self.bg.b));
        defer if (bg_brush) |b| {
            _ = w32.DeleteObject(b);
        };
        var full: w32.RECT = .{ .left = 0, .top = 0, .right = width, .bottom = height };
        if (bg_brush) |b| _ = w32.FillRect(hdc, &full, b);
    }

    const failure = self.failure orelse return;
    if (self.state != .failed) return;
    paintErrorCard(hdc, width, height, self.scale, self.bg, failure);
}

/// On glass, the host's pixels are the sheet over the pane's slice of the
/// desk (T1885) - what a see-through page shows, and what is on screen
/// before a page or around the error card, as it is under a terminal. False
/// off glass, or when no buffer could be made: the caller fills `bg`.
fn paintGlass(self: *ViewerPane, hdc: w32.HDC, width: i32, height: i32, sheet: w32.RECT) bool {
    const g = self.glass orelse return false;
    const r = clipToClient(sheet, width, height) orelse return true;
    const rw = r.right - r.left;
    const rh = r.bottom - r.top;
    const t0 = std.time.Instant.now() catch null;
    defer {
        glass_cost.paints +|= 1;
        glass_cost.pixels +|= @intCast(rw * rh);
        glass_cost.ns +|= sinceNs(t0);
    }
    const n: usize = @intCast(rw * rh);
    const had = self.glass_buf.len;
    const px = self.glassPixels(n, @as(usize, @intCast(@max(width, 0))) * @as(usize, @intCast(@max(height, 0)))) orelse return false;
    if (self.glass_buf.len != had) glass_cost.allocs +|= 1;
    // Shared among the sheet workers (T2702), from the region's own origin
    // in the desk, so a part of the client gets the same pixels a whole
    // paint would put there.
    const tr = std.time.Instant.now() catch null;
    // Out of the desk the window painted (T1923) when it holds the region -
    // a drag's larger canvas included - else the gradient, evaluated.
    const from_desk = if (self.glass_desk) |pd| if (pd.cached()) |d|
        sheet_workers.glassSheetFromDesk(px, @intCast(rw), @intCast(rh), g.rect[0] + r.left, g.rect[1] + r.top, d.pixels, @intCast(d.w), @intCast(d.h), self.bg, g.sheet)
    else
        false else false;
    if (from_desk) {
        glass_cost.desk_paints +|= 1;
    } else sheet_workers.glassSheetRegion(px, @intCast(rw), @intCast(rh), g.rect[0] + r.left, g.rect[1] + r.top, g.full_w, g.full_h, g.palette, self.bg, g.sheet);
    glass_cost.render_ns +|= sinceNs(tr);
    var bmi = std.mem.zeroes(w32.BITMAPINFO);
    bmi.bmiHeader.biSize = @sizeOf(w32.BITMAPINFOHEADER);
    bmi.bmiHeader.biWidth = rw;
    bmi.bmiHeader.biHeight = -rh; // top-down
    bmi.bmiHeader.biPlanes = 1;
    bmi.bmiHeader.biBitCount = 32;
    _ = w32.StretchDIBits(hdc, r.left, r.top, rw, rh, 0, 0, rw, rh, px.ptr, &bmi, w32.DIB_RGB_COLORS, w32.SRCCOPY);
    return true;
}

/// At least `n` pixels of the kept glass buffer (T3041), for a paint of a
/// `client`-pixel pane. Sized by `glassBufLen`. Null when the memory is not
/// there; the caller then fills `bg` as it does off glass.
fn glassPixels(self: *ViewerPane, n: usize, client: usize) ?[]u32 {
    if (glassBufLen(self.glass_buf.len, n, client)) |want| {
        const next = std.heap.page_allocator.alloc(u32, want) catch return null;
        self.releaseGlassBuf();
        self.glass_buf = next;
    }
    return self.glass_buf[0..n];
}

/// The length the glass buffer should become, or null to keep the `have` it
/// is. It grows to `n` plus a quarter's headroom so a widening drag
/// reallocates a handful of times rather than on every step (T3041), and it
/// SHRINKS (T3310) once the pane is so much smaller that the buffer is more
/// than half again its whole client - a pane that was maximised at 4K once
/// held 41 MB for the rest of its life. Shrinking is keyed on the CLIENT, not
/// on `n`: a partial repaint is small whatever the pane is, and must not cost
/// an allocation. Grow-at-1.25x and shrink-past-1.5x leave a band between
/// them, so a drag that wavers around one size does not reallocate on every
/// step.
fn glassBufLen(have: usize, n: usize, client: usize) ?usize {
    const whole = @max(n, client);
    if (have < n) return whole + whole / 4;
    if (have > whole + whole / 2) return whole + whole / 4;
    return null;
}

fn releaseGlassBuf(self: *ViewerPane) void {
    if (self.glass_buf.len != 0) std.heap.page_allocator.free(self.glass_buf);
    self.glass_buf = &.{};
}

/// `r` cut to a `width` x `height` client; null when nothing is left.
fn clipToClient(r: w32.RECT, width: i32, height: i32) ?w32.RECT {
    const c: w32.RECT = .{
        .left = @max(r.left, 0),
        .top = @max(r.top, 0),
        .right = @min(r.right, width),
        .bottom = @min(r.bottom, height),
    };
    if (c.right <= c.left or c.bottom <= c.top) return null;
    return c;
}

/// The part of `dirty` the glass sheet must be laid over (T3041): all of
/// it, less `page` - the rect an opaque page covers, whose sheet nobody can
/// see. Only an edge is trimmed (the page always spans the host's width, from
/// the nav band down), so a page inside the rect leaves it whole. Empty
/// (`bottom <= top` or `right <= left`) when the page covers all of it.
pub fn glassSheetRect(dirty: w32.RECT, page: ?w32.RECT) w32.RECT {
    var r = dirty;
    const p = page orelse return r;
    if (p.left <= r.left and p.right >= r.right) {
        if (p.top <= r.top and p.bottom > r.top) r.top = @min(p.bottom, r.bottom);
        if (p.bottom >= r.bottom and p.top < r.bottom) r.bottom = @max(p.top, r.top);
    }
    if (p.top <= r.top and p.bottom >= r.bottom) {
        if (p.left <= r.left and p.right > r.left) r.left = @min(p.right, r.right);
        if (p.right >= r.right and p.left < r.right) r.right = @max(p.left, r.left);
    }
    return r;
}

/// What the hosts' glass sheets cost (T2695), summed until the window reads
/// it into `GHOZTTY_RESIZE_TRACE`'s `burst-nav` line: on glass a viewer
/// host lays the sheet under its whole client on every paint.
pub const GlassCost = struct {
    paints: u32 = 0,
    pixels: u64 = 0,
    ns: u64 = 0,
    /// The part of `ns` spent rendering the sheet's pixels (T2702); the rest
    /// is the buffer and the blit.
    render_ns: u64 = 0,
    /// Paints that had to grow the kept buffer (T3041); a resize sweep that
    /// reads one per paint has lost the reuse.
    allocs: u32 = 0,
    /// Paints whose sheet was read out of the window's desk (T1923) rather
    /// than evaluated; `paints` less this is how often the gradient ran.
    desk_paints: u32 = 0,
};
pub var glass_cost: GlassCost = .{};

/// Lay the sheet UNDER the web view too (T1885). A transparent WebView2
/// shows the host window's own pixels beneath it, and `WS_CLIPCHILDREN`
/// keeps `BeginPaint` off exactly those, so the area would hold whatever was
/// there before the browser's window arrived. This DC reaches under
/// children; our own child windows (the nav bar, the contents card, the
/// find bar) are cut out of it, since they paint themselves
/// and nothing would tell them they had been painted over. They are told
/// apart by class (`isOwnChrome`): the browser's window is in this process
/// too, so the process cannot say which is which.
fn paintUnderPage(self: *ViewerPane, dirty: ?w32.RECT) void {
    if (self.glass == null) return;
    const h = self.hwnd orelse return;
    var r: w32.RECT = undefined;
    if (w32.GetClientRect(h, &r) == 0) return;
    const width = r.right - r.left;
    const height = r.bottom - r.top;
    // A ready live page is opaque, so the sheet under it is never seen.
    // Before it is ready the sheet is what shows (T1885), so it goes there
    // too - and the paint that stops skipping lays the whole client.
    const opaque_page: ?w32.RECT = if (self.state == .ready and !self.drawsOnGlass()) self.page_rect else null;
    if ((opaque_page != null) != self.glass_skipped_page) self.glass_full_due = true;
    // Only what was invalidated (T3041): one card's repaint no longer
    // re-lays the sheet under the whole client. Unless the sheet changed.
    const full = self.glass_full_due or dirty == null;
    const area = if (full) r else (clipToClient(dirty.?, width, height) orelse return);
    const dc = w32.GetDCEx(h, null, w32.DCX_CACHE | w32.DCX_CLIPSIBLINGS) orelse return;
    defer _ = w32.ReleaseDC(h, dc);
    _ = w32.IntersectClipRect(dc, area.left, area.top, area.right, area.bottom);
    var child = w32.GetWindow(h, w32.GW_CHILD);
    while (child) |c| : (child = w32.GetWindow(c, w32.GW_HWNDNEXT)) {
        if (w32.IsWindowVisible(c) == 0 or !isOwnChrome(c)) continue;
        var wr: w32.RECT = undefined;
        if (w32.GetWindowRect(c, &wr) == 0) continue;
        var pts = [2]w32.POINT{ .{ .x = wr.left, .y = wr.top }, .{ .x = wr.right, .y = wr.bottom } };
        _ = w32.ScreenToClient(h, &pts[0]);
        _ = w32.ScreenToClient(h, &pts[1]);
        _ = w32.ExcludeClipRect(dc, pts[0].x, pts[0].y, pts[1].x, pts[1].y);
    }
    self.paintRect(dc, width, height, glassSheetRect(area, opaque_page));
    self.glass_full_due = false;
    self.glass_skipped_page = opaque_page != null;
    // A drag-hidden nav bar's band (T2767), over the sheet just laid there.
    if (self.nav) |nav| _ = nav.paintDeferred(dc);
}

/// Paint what a resize just uncovered, before the pass that made it ends
/// (T2654). A live layout pass moves the host with `SWP_NOREDRAW`, so no
/// `WM_PAINT` is coming for the grown strip and the compositor shows it
/// unpainted; and WebView2 renders the new size a frame or two after its
/// host, so the strip shows between the page and the card's rim on most
/// frames of a right-edge drag. Under the page it is laid in the page's own
/// colour, which is what the card's rim already edges, so the lag reads as
/// page; elsewhere it is what `WM_PAINT` would lay there - the sheet, or `bg`.
fn paintGrownStrips(self: *ViewerPane, h: w32.HWND, old_w: i32, old_h: i32, width: i32, height: i32) void {
    if (self.state == .failed) return; // the error card is laid out whole by WM_PAINT
    if (w32.IsWindowVisible(h) == 0) return;
    const strips = viewer_glass.grownStrips(old_w, old_h, width, height);
    if (strips[0] == null and strips[1] == null) return;
    const dc = w32.GetDCEx(h, null, w32.DCX_CACHE | w32.DCX_CLIPSIBLINGS) orelse return;
    defer _ = w32.ReleaseDC(h, dc);
    var child = w32.GetWindow(h, w32.GW_CHILD);
    while (child) |c| : (child = w32.GetWindow(c, w32.GW_HWNDNEXT)) {
        if (w32.IsWindowVisible(c) == 0 or !isOwnChrome(c)) continue;
        var wr: w32.RECT = undefined;
        if (w32.GetWindowRect(c, &wr) == 0) continue;
        var pts = [2]w32.POINT{ .{ .x = wr.left, .y = wr.top }, .{ .x = wr.right, .y = wr.bottom } };
        _ = w32.ScreenToClient(h, &pts[0]);
        _ = w32.ScreenToClient(h, &pts[1]);
        _ = w32.ExcludeClipRect(dc, pts[0].x, pts[0].y, pts[1].x, pts[1].y);
    }
    const opaque_page: ?w32.RECT = if (self.state == .ready and !self.drawsOnGlass()) self.page_rect else null;
    const fill = self.cardColors().fill;
    const page_brush = if (opaque_page != null) w32.CreateSolidBrush(w32.RGB(fill.r, fill.g, fill.b)) else null;
    defer if (page_brush) |b| {
        _ = w32.DeleteObject(b);
    };
    for (strips) |maybe| {
        const s = maybe orelse continue;
        const r: w32.RECT = .{ .left = s.left, .top = s.top, .right = s.right, .bottom = s.bottom };
        const saved = w32.SaveDC(dc);
        defer _ = w32.RestoreDC(dc, saved);
        _ = w32.IntersectClipRect(dc, r.left, r.top, r.right, r.bottom);
        self.paintRect(dc, width, height, glassSheetRect(r, opaque_page));
    }
    // The whole page, not only the strip: the browser follows its host's
    // MOVE a frame late as well as its size, so on a step that both moves and
    // grows the host (a split's right pane on a right-edge drag) the host's
    // own pixels under the page's old place show too - and the host never
    // paints there otherwise (T3041 skips under an opaque page). The browser
    // composes over all of it once it has caught up.
    if (opaque_page) |p| if (page_brush) |b| {
        var under = p;
        _ = w32.FillRect(dc, &under, b);
    };
    if (self.nav) |nav| _ = nav.paintDeferred(dc);
}

/// Whether a child of the host is one of our own GDI windows - every class
/// this app registers is named `Ghoztty...` - rather than the browser's.
fn isOwnChrome(child: w32.HWND) bool {
    const prefix = std.unicode.utf8ToUtf16LeStringLiteral("Ghoztty");
    var cls: [64]u16 = undefined;
    const n = w32.GetClassNameW(child, &cls, cls.len);
    if (n <= 0) return false;
    return std.mem.startsWith(u16, cls[0..@intCast(n)], prefix);
}

/// The native, owner-painted error card (T90a design §2). Free function taking
/// its colors and geometry, so the card is one thing to look at and one thing
/// to test — `viewer_error_card.zig` owns every number in it.
fn paintErrorCard(
    hdc: w32.HDC,
    width: i32,
    height: i32,
    scale: f32,
    bg: color_math.Rgb,
    failure: webview2.Failure,
) void {
    const m = error_card.layout(width, height, scale) orelse return;

    // The card is a wash over the pane background, exactly like the banner's
    // glass card — one card treatment for the app, not a second one invented
    // here. Text and the hairline rim come from `chrome_theme`, so the card
    // meets the same contrast floors as every other surface.
    const card_bg = color_math.wash(bg, if (color_math.isLight(bg)) 0.04 else 0.06);
    const text = chrome_theme.textOn(card_bg);
    const subtle = chrome_theme.textSecondaryOn(card_bg);

    const fill = w32.CreateSolidBrush(w32.RGB(card_bg.r, card_bg.g, card_bg.b)) orelse return;
    defer _ = w32.DeleteObject(fill);
    const rim = w32.CreatePen(
        w32.PS_SOLID,
        @max(@as(i32, @intFromFloat(@round(scale))), 1),
        w32.RGB(subtle.r, subtle.g, subtle.b),
    );
    defer if (rim) |p| {
        _ = w32.DeleteObject(p);
    };

    const old_brush = w32.SelectObject(hdc, fill);
    defer _ = w32.SelectObject(hdc, old_brush);
    const old_pen = if (rim) |p| w32.SelectObject(hdc, p) else null;
    defer if (rim != null) {
        _ = w32.SelectObject(hdc, old_pen);
    };
    _ = w32.RoundRect(
        hdc,
        m.card.left,
        m.card.top,
        m.card.right,
        m.card.bottom,
        m.radius * 2,
        m.radius * 2,
    );

    const body = type_ramp.body(scale);
    const caption = type_ramp.caption(scale);
    const msg_font = w32.CreateFontW(
        -body.height,
        0,
        0,
        0,
        type_ramp.weight_semibold,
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
    defer if (msg_font) |f| {
        _ = w32.DeleteObject(f);
    };
    const hint_font = w32.CreateFontW(
        -caption.height,
        0,
        0,
        0,
        type_ramp.weight_normal,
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
    defer if (hint_font) |f| {
        _ = w32.DeleteObject(f);
    };

    _ = w32.SetBkMode(hdc, w32.TRANSPARENT);
    const flags = w32.DT_CENTER | w32.DT_SINGLELINE | w32.DT_VCENTER;

    drawLine(hdc, msg_font, text, failure.message(), m.message, flags);
    drawLine(hdc, hint_font, subtle, failure.hint(), m.hint, flags);
}

fn drawLine(
    hdc: w32.HDC,
    font: ?*anyopaque,
    color: color_math.Rgb,
    text: []const u8,
    rect: error_card.Rect,
    flags: u32,
) void {
    // The strings are short, fixed English sentences from `webview2.Failure`;
    // a stack buffer is the right size for them and cannot fail at paint time,
    // which an allocation could.
    var buf: [256]u16 = undefined;
    const len = std.unicode.utf8ToUtf16Le(&buf, text) catch return;
    const old_font = if (font) |f| w32.SelectObject(hdc, f) else null;
    defer if (font != null) {
        _ = w32.SelectObject(hdc, old_font);
    };
    _ = w32.SetTextColor(hdc, w32.RGB(color.r, color.g, color.b));
    var r: w32.RECT = .{
        .left = rect.left,
        .top = rect.top,
        .right = rect.right,
        .bottom = rect.bottom,
    };
    _ = w32.DrawTextW(hdc, buf[0..len].ptr, @intCast(len), &r, flags);
}

// -------------------------------------------------------------------------
// Window procedure
// -------------------------------------------------------------------------

fn fromHwnd(hwnd: w32.HWND) ?*ViewerPane {
    const ptr = w32.GetWindowLongPtrW(hwnd, w32.GWLP_USERDATA);
    if (ptr == 0) return null;
    return @ptrFromInt(@as(usize, @bitCast(ptr)));
}

pub fn wndProc(
    hwnd: w32.HWND,
    msg: u32,
    wparam: usize,
    lparam: isize,
) callconv(.winapi) isize {
    const self = fromHwnd(hwnd) orelse
        return w32.DefWindowProcW(hwnd, msg, wparam, lparam);

    switch (msg) {
        w32.WM_SIZE => {
            Window.traceRenderStage("viewer-size", self.hwnd);
            self.resizes +%= 1;
            // A composition-hosted page's container takes the new clip now,
            // into the batch's held commit (T4077).
            self.placeCompPage();
            // Inside a live batch's `EndDeferWindowPos` the bounds sync (nav
            // bar, put_Bounds: ~2.5 ms) waits until the terminals' held resize
            // work has woken their renderers (T2838). Routed through
            // `pane_view`: a bare test pane has no window and syncs here.
            if (self.pane_view) |pv| if (pv.parentWindow().holdViewerSync(self)) return 0;
            // An unheld sync runs inside the move; the pane-move trace names
            // it apart from the OS time (T2866).
            var t0: i64 = 0;
            const timed = Window.batchCostOn();
            if (timed) _ = w32.QueryPerformanceCounter(&t0);
            // A new size is a new sheet under every pixel (T3041).
            self.glass_full_due = true;
            self.syncBounds();
            if (timed) handler_cost.size_qpc +%= qpcSince(t0);
            Window.traceRenderStage("viewer-synced", self.hwnd);
            return 0;
        },

        // The host window moved inside its parent (a divider drag, a tab
        // switch). WebView2 caches the screen position of its parent chain for
        // hit-testing and IME placement, and only this call refreshes it.
        w32.WM_MOVE => {
            // Not on every step of a window-edge drag (T2577): ~0.4 ms of the
            // layout batch each time, for hit-testing and IME placement that
            // nothing uses while the size loop holds the mouse.
            // A fold glide pays it on every frame, deliberately (T2866): the
            // release trace measured it at ~2.6 ms over a whole glide's ~7k
            // pane moves, so deferring it would buy nothing a frame can show.
            // A composition-hosted page's container moves on every step
            // (T4077): it is the page itself, not a cache of where it is.
            self.placeCompPage();
            if (self.in_size_loop and !resize_paint.liveViewerMoves()) {
                self.move_owed = true;
                return 0;
            }
            Window.traceRenderStage("viewer-move", self.hwnd);
            var t0: i64 = 0;
            const timed = Window.batchCostOn();
            if (timed) _ = w32.QueryPerformanceCounter(&t0);
            if (self.controller) |c| c.notifyParentWindowPositionChanged();
            if (timed) handler_cost.move_qpc +%= qpcSince(t0);
            Window.traceRenderStage("viewer-moved", self.hwnd);
            return 0;
        },

        // Shown or hidden at the same rect (hero steps): no WM_SIZE or
        // WM_MOVE, so the page's clip follows here (T4647).
        w32.WM_WINDOWPOSCHANGED => {
            const r = w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            const pos: *const w32.WINDOWPOS = @ptrFromInt(@as(usize, @bitCast(lparam)));
            if (viewer_comp.placeOnPosChange(pos.flags, self.comp_visual != null)) self.placeCompPage();
            return r;
        },

        w32.WM_SETFOCUS => {
            self.focus();
            // The tab label follows its FOCUSED pane (T92), so a viewer taking
            // focus has to become the tab's active pane and relabel it — the
            // same two lines the terminal's WndProc runs. Without them, clicking
            // from a terminal into a viewer leaves the tab named after the pane
            // the user just left, and a later `DocumentTitleChanged` is filtered
            // out by `onPaneTitleChanged`'s active-pane guard.
            self.becomeActivePane();
            return 0;
        },

        // Focus went straight into the page (T1809) — the click path, which
        // never reaches the `WM_SETFOCUS` above. `focus()` is not called: the
        // browser already holds focus, and asking it to move again is noise.
        WM_APP_VIEWER_GOT_FOCUS => {
            self.focused = true;
            self.becomeActivePane();
            return 0;
        },

        w32.WM_KILLFOCUS => {
            self.focused = false;
            return 0;
        },

        // A forwarded app keybind chord (T394), posted by the accelerator
        // handler after it claimed the key. Resolve the chord AGAIN against
        // the current keybind table (a config reload may have landed in
        // between; one message-loop hop is exactly the window where that can
        // happen), then dispatch. NOTHING may touch `self` after the
        // dispatch: `close_surface` frees this very pane (and this HWND)
        // before `performViewerBindingAction` returns.
        WM_APP_VIEWER_ACCEL => {
            const vk: u16 = @intCast(wparam & 0xFFFF);
            const extended = (wparam & (1 << 16)) != 0;
            const mods: inputpkg.Mods = @bitCast(@as(u16, @intCast(lparam & 0xFFFF)));
            // Same order as the claim (T161): zoom, then the pane-scoped
            // chords, then the app keybind table. Both pane legs act on
            // `self` and return — only the app-action leg below has the
            // "nothing may touch self afterwards" hazard.
            if (self.mode == .image and viewer_accel.copyChord(vk, mods)) {
                self.copyImage();
                return 0;
            }
            if (viewer_accel.zoomAction(vk, mods)) |za| {
                self.handleZoom(za);
                return 0;
            }
            if (viewer_accel.paneChord(vk, mods)) |chord| {
                self.handlePaneChord(chord);
                return 0;
            }
            if (self.findEscapeAction(vk, mods)) |_| {
                self.closeFind();
                return 0;
            }
            // Window chords, same order as the claim above and for the same
            // reason (T746). Routed through `pane_view` rather than the raw
            // `parent_window` back-pointer, which a bare test pane leaves
            // undefined — the pattern the hero-mode arm below already uses.
            if (window_chord.classify(vk, mods, self.chordState())) |chord| switch (chord) {
                .new_remote_window => {
                    if (self.pane_view) |pv| {
                        log.info("machine chooser: opening via ctrl+shift+n (viewer focus)", .{});
                        pv.parentWindow().openMachineChooser();
                    }
                    return 0;
                },
                .leave_rearrange_mode => {
                    if (self.pane_view) |pv| _ = pv.parentWindow().leaveRearrangeMode();
                    return 0;
                },
            };
            _ = self.bindingChord(vk, extended, mods, true);
            return 0;
        },

        // The palette's "Open Browser Pane" asking for the caret, one queue
        // hop after the pane's own deferred focus (T396).
        WM_APP_VIEWER_FOCUS_ADDRESS => {
            _ = self.focusAddressBar();
            return 0;
        },

        // The watcher thread saw the document change (T391). Do NOT re-render
        // here — restart the debounce. `SetTimer` with an id that already has a
        // timer RESETS it, which is exactly Mac's cancel-and-reschedule, so a
        // burst of notifications collapses into one render after the writes
        // stop.
        WM_APP_VIEWER_RELOAD => {
            _ = w32.SetTimer(hwnd, reload_timer_id, reload_debounce_ms, null);
            return 0;
        },

        // `startWhenShown`'s hop (T3036): whatever built this pane has finished
        // arranging the window. Visible now means somebody can see it; hidden
        // means a background tab, which starts on its first `setVisible(true)`.
        WM_APP_VIEWER_START => {
            if (self.visible) {
                _ = self.payDeferredStart();
            } else if (self.deferred_start != null) {
                log.debug("viewer pane {s}: hidden at birth, web view deferred until shown", .{self.paneId()});
            }
            return 0;
        },

        // The scroll read of a re-host came back (T4099).
        WM_APP_VIEWER_REHOST => {
            self.rehost();
            return 0;
        },

        // A process the page runs in died (T3107).
        WM_APP_VIEWER_PROCESS_FAILED => {
            const action = std.meta.intToEnum(viewer_process.Action, wparam) catch return 0;
            self.handleProcessFailed(action);
            return 0;
        },

        // The image decode worker has a picture (T3043), on the same terms.
        WM_APP_VIEWER_IMAGE => {
            const decoder = if (self.image_decode) |*d| d else return 0;
            const job = decoder.complete() orelse return 0;
            defer job.finish();
            const p = self.pending orelse return 0;
            if (job.stage != null) self.showStaged(p.alloc, job) else self.answerImage(p.alloc, job);
            return 0;
        },

        // The document read worker has a script (T3224), on the same terms.
        WM_APP_VIEWER_DOCUMENT => {
            self.completeDocument();
            return 0;
        },

        // The resource worker has answers (T3245), on the same terms. One
        // post may carry several, or none (an earlier post took them).
        WM_APP_VIEWER_RESOURCE => {
            self.completeResources();
            return 0;
        },

        // The diff worker has an answer (T463), on the same terms.
        WM_APP_VIEWER_DIFF => {
            if (self.pending) |p| self.completeDiff(p.alloc);
            return 0;
        },

        // The page called `window.close()` (T163) — Mac's `webViewDidClose`.
        // Closes this pane and nothing else: for the single-pane popup window
        // that IS the window, matching browser semantics, and if the user has
        // since split it, only the popup pane goes. Viewers own no process, so
        // there is nothing to confirm. NOTHING may touch `self` afterwards —
        // `close_surface` frees this very pane and this HWND, the same hazard
        // `WM_APP_VIEWER_ACCEL` documents.
        WM_APP_VIEWER_CLOSE => {
            const close = self.close_from_page orelse return 0;
            close(self);
            return 0;
        },

        // A right-click on a link in the page, one hop out of the web view's
        // own callback (T826). The menu is modal, so this is the earliest place
        // it can be tracked without holding the browser process blocked.
        WM_APP_VIEWER_LINK_MENU => {
            if (self.pending) |p| self.showLinkMenu(p.alloc);
            return 0;
        },

        w32.WM_TIMER => {
            if (wparam == diff_timer_id) {
                // The working-tree poll (T463). Repeating, not one-shot: it is
                // a question about a repository that never stops being asked
                // while the pane is open. Re-entrancy is the probe's problem
                // and it has an answer — one worker, and a tick that lands on
                // a busy one is DROPPED (T1654) — so a slow `git diff` can
                // neither stack spawns behind itself nor chain them
                // back-to-back for the life of the pane.
                //
                // Hidden (T2913): the window is minimized or covered, or the
                // pane's tab is not showing. Nobody can read the answer, so
                // the tick runs no git and `setVisible(true)` catches up once.
                // Since T3049 a hide stops this timer outright, so this branch
                // is only the net for a tick that raced the hide.
                if (!self.diff_poll_gate.tick(self.visible)) return 0;
                self.pollDiff();
                return 0;
            }
            if (wparam == hang_timer_id) {
                _ = w32.KillTimer(hwnd, hang_timer_id);
                self.hangGraceOver();
                return 0;
            }
            if (wparam == suspend_timer_id) {
                // One-shot (T3035): the pane has stayed hidden for the whole
                // delay, so its page is put to sleep.
                _ = w32.KillTimer(hwnd, suspend_timer_id);
                self.suspendIfStillHidden();
                return 0;
            }
            if (wparam != reload_timer_id) {
                return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            }
            // One-shot: killed BEFORE the render, so a slow render cannot be
            // re-entered by its own timer still firing underneath it.
            _ = w32.KillTimer(hwnd, reload_timer_id);
            // The watcher's reason, not the chrome's: a rendered `.html` page
            // reloads in place here so a save keeps the reader's scroll (T601).
            // Through the T3037 gate: a hidden pane owes it, an unchanged file
            // skips it.
            self.fileSaved();
            return 0;
        },

        // Every pixel is painted in WM_PAINT; erasing first is one full-window
        // fill of flicker per resize.
        w32.WM_ERASEBKGND => return 1,

        // A composition-hosted page has no window of its own (T4077): the
        // host forwards it the mouse and asks it for the cursor.
        w32.WM_MOUSEMOVE...w32.WM_MOUSEHWHEEL, w32.WM_MOUSELEAVE => {
            if (self.forwardCompMouse(hwnd, msg, wparam, lparam)) return 0;
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_SETCURSOR => {
            if (self.compCursor(hwnd, lparam)) return 1;
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        // Accessibility, the same way (T4080): a composition-hosted page has
        // no child window for UI Automation to find, so the host answers for
        // it with the page's own provider. Only UIA's own question; MSAA's
        // OBJID_CLIENT keeps DefWindowProc's answer, as on the child-window
        // path, so no oleacc proxy is built here that was not before (T48).
        w32.WM_GETOBJECT => {
            if (@as(i32, @truncate(lparam)) == strip_uia_provider.UiaRootObjectId) {
                if (self.compUiaRoot(hwnd, wparam, lparam)) |r| return r;
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        // Touch and pen, the same way (T4079). A pointer the page does not
        // take goes on to DefWindowProc, which makes mouse messages of it.
        w32.WM_POINTERUPDATE...w32.WM_POINTERLEAVE => {
            if (self.forwardCompPointer(hwnd, msg, wparam)) return 0;
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },

        w32.WM_PAINT => {
            // The update region's bounds, read before BeginPaint validates
            // it (T3041). A change to the sheet itself repaints the whole
            // client anyway (`glass_full_due`), so this only ever trims an
            // ordinary partial repaint.
            var dirty: w32.RECT = undefined;
            const has_dirty = w32.GetUpdateRect(hwnd, &dirty, 0) != 0;
            var ps: w32.PAINTSTRUCT = undefined;
            const hdc = w32.BeginPaint(hwnd, &ps) orelse return 0;
            // On glass the whole client is painted once, under the web view
            // as well, by `paintUnderPage` - after EndPaint, whose DC is
            // clipped away from exactly the part that needs it.
            var r: w32.RECT = undefined;
            if (self.glass == null and w32.GetClientRect(hwnd, &r) != 0) {
                self.paint(hdc, r.right - r.left, r.bottom - r.top);
                // The nav bar's band while a drag has its window hidden
                // (T2767); on glass `paintUnderPage` lays it.
                if (self.nav) |nav| _ = nav.paintDeferred(hdc);
            }
            _ = w32.EndPaint(hwnd, &ps);
            self.paintUnderPage(if (has_dirty) dirty else null);
            return 0;
        },
        // The same page into a caller's DC, so a pixel probe can photograph
        // the viewer synchronously rather than through DWM's asynchronous copy
        // of the composited surface, which tears (T835/T940).
        w32.WM_PRINTCLIENT => {
            if (wparam == 0) return 0;
            var r: w32.RECT = undefined;
            if (w32.GetClientRect(hwnd, &r) == 0) return 0;
            self.paint(@ptrFromInt(wparam), r.right - r.left, r.bottom - r.top);
            // What the screen shows while a drag has the nav bar hidden (T2767).
            if (self.nav) |nav| _ = nav.paintDeferred(@ptrFromInt(wparam));
            return 0;
        },

        else => return w32.DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

// -------------------------------------------------------------------------
// Tests
// -------------------------------------------------------------------------

const testing = std.testing;
/// Test-only: the loopback page server below. See `TestPage.serve` for why
/// `std.net.Stream`'s own read/write cannot be used on Windows.
const socket_rw = @import("../../remote/socket_rw.zig");

test "T3041: the glass sheet is laid over the dirty rect, less an opaque page" {
    const R = w32.RECT;
    const eq = struct {
        fn f(want: R, got: R) !void {
            try testing.expectEqual(want.left, got.left);
            try testing.expectEqual(want.top, got.top);
            try testing.expectEqual(want.right, got.right);
            try testing.expectEqual(want.bottom, got.bottom);
        }
    }.f;
    const client: R = .{ .left = 0, .top = 0, .right = 800, .bottom = 600 };
    const page: R = .{ .left = 0, .top = 40, .right = 800, .bottom = 600 };
    // No page: the dirty rect, whole.
    try eq(client, glassSheetRect(client, null));
    // A page under everything but the nav band: only the band is laid.
    try eq(.{ .left = 0, .top = 0, .right = 800, .bottom = 40 }, glassSheetRect(client, page));
    // A dirty rect wholly under the page: nothing.
    const under = glassSheetRect(.{ .left = 10, .top = 100, .right = 200, .bottom = 300 }, page);
    try testing.expect(under.bottom <= under.top);
    try testing.expect(clipToClient(under, 800, 600) == null);
    // Straddling the page's top edge: the part above it.
    try eq(.{ .left = 10, .top = 20, .right = 200, .bottom = 40 }, glassSheetRect(.{ .left = 10, .top = 20, .right = 200, .bottom = 90 }, page));
    // A page that does not span the rect leaves it whole, rather than
    // guessing at an L-shape.
    const narrow: R = .{ .left = 100, .top = 0, .right = 300, .bottom = 600 };
    try eq(client, glassSheetRect(client, narrow));
    // A page covering the rect's full height trims from the side.
    try eq(.{ .left = 300, .top = 0, .right = 800, .bottom = 600 }, glassSheetRect(.{ .left = 200, .top = 0, .right = 800, .bottom = 600 }, .{ .left = 0, .top = 0, .right = 300, .bottom = 600 }));
    // Clipping to the client.
    try eq(.{ .left = 0, .top = 0, .right = 800, .bottom = 600 }, clipToClient(.{ .left = -5, .top = -5, .right = 900, .bottom = 700 }, 800, 600).?);
    try testing.expect(clipToClient(.{ .left = 800, .top = 0, .right = 900, .bottom = 10 }, 800, 600) == null);
}

test "T3310: the glass buffer grows with headroom and shrinks when the pane gets much smaller" {
    const n1080 = 1400 * 900;
    // Empty: grows to the whole client plus a quarter, even for a partial paint.
    try testing.expectEqual(@as(?usize, n1080 + n1080 / 4), glassBufLen(0, 100, n1080));
    // Big enough, same pane: kept, for whole and partial paints alike.
    try testing.expectEqual(@as(?usize, null), glassBufLen(n1080 + n1080 / 4, n1080, n1080));
    try testing.expectEqual(@as(?usize, null), glassBufLen(n1080 + n1080 / 4, 10 * 10, n1080));
    // A 4K buffer under a 1400x900 pane comes down to that pane's size.
    const n4k = 3840 * 2160;
    try testing.expectEqual(@as(?usize, n1080 + n1080 / 4), glassBufLen(n4k + n4k / 4, 50, n1080));
    // Within the band (up to 1.5x the client) nothing moves: a drag that
    // wavers around one size does not reallocate on every step.
    try testing.expectEqual(@as(?usize, null), glassBufLen(n1080 + n1080 / 2, n1080, n1080));
    try testing.expectEqual(@as(?usize, n1080 + n1080 / 4), glassBufLen(n1080 + n1080 / 2 + 1, n1080, n1080));
    // Growing past it reallocates with headroom again.
    try testing.expectEqual(@as(?usize, 2 * n1080 + n1080 / 2), glassBufLen(n1080 + n1080 / 4, 2 * n1080, 2 * n1080));
    // A rect bigger than the client (never expected) is still served.
    try testing.expectEqual(@as(?usize, 250), glassBufLen(0, 200, 0));
}

test "T2635: an opening card takes the page at its new size, never the old layout's capture" {
    // The page at the size asked, and a pixel off under a fractional scale.
    try testing.expect(exactFits(900, 640, 900, 640));
    try testing.expect(exactFits(900, 640, 901, 639));
    // The old layout's capture: the strip's, or the size it was folded at.
    try testing.expect(!exactFits(900, 640, 12, 640));
    try testing.expect(!exactFits(900, 640, 450, 640));
    try testing.expect(!exactFits(900, 640, 900, 600));
}

test "viewer pane id is a valid pane id" {
    // Constructing needs a Window, which needs an app runtime; the id
    // formatting itself is what matters here and is pure.
    var buf: pane_id_mod.Buf = undefined;
    const id = pane_id_mod.format(&buf, [_]u8{7} ** 16);
    try std.testing.expect(pane_id_mod.isValid(id));
}

test "T591: a restored viewer adopts its recorded pane id, and only a valid one" {
    var pane: ViewerPane = .{};
    const generated = pane_id_mod.generate(&pane.pane_id);
    var generated_copy: pane_id_mod.Buf = undefined;
    @memcpy(&generated_copy, generated[0..pane_id_mod.len]);

    // Null (every non-restore open path): the generated id stands.
    pane.adoptPaneId(null);
    try testing.expectEqualStrings(&generated_copy, pane.paneId());

    // Garbage from a corrupt manifest: dropped, so the pane still answers to a
    // well-formed id rather than to nothing addressable.
    pane.adoptPaneId("not-a-uuid");
    try testing.expectEqualStrings(&generated_copy, pane.paneId());
    try testing.expect(pane_id_mod.isValid(pane.paneId()));

    // The restore case: the recorded id replaces the generated one, so
    // `--target=<id>` still names this pane after the app was relaunched.
    const recorded = "1E5F0A2C-3D4B-4A6E-8F90-ABCDEF012345";
    pane.adoptPaneId(recorded);
    try testing.expectEqualStrings(recorded, pane.paneId());
}

test "T594: a test build never hands a shell-open to the OS" {
    // The claim is structural — `builtin.is_test` short-circuits `shellOpen`
    // before `ShellExecuteW` — and this proves the observable half: with a
    // sink installed the refused handoff is RECORDED, so any future path that
    // reaches `shellOpen` under test shows up in a sink assertion instead of
    // as an Edge window on the user's desktop (the T594 leak).
    const alloc = testing.allocator;
    var sink: LinkSink = .{ .alloc = alloc };
    defer sink.deinit();
    link_sink = &sink;
    defer link_sink = null;

    var pane: ViewerPane = .{};
    pane.shellOpen(alloc, "http://127.0.0.1:1/t594.html");
    try testing.expectEqual(@as(usize, 1), sink.entries.items.len);
    try testing.expectEqualStrings(
        "shell:http://127.0.0.1:1/t594.html",
        sink.entries.items[0],
    );
}

test "the 3-tier resolver picks the right tier, against a real tree" {
    // `viewer_content.zig` owns the PATH math and tests it exhaustively without
    // a filesystem. What can only be checked here is the part that stats: the
    // tiers are tried in order, a directory is not a resource, and a name that
    // exists in two tiers resolves to the bundled one.
    const alloc = testing.allocator;

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("assets");
    try tmp.dir.makePath("doc/pics");
    try tmp.dir.makePath("assets/sub");
    try tmp.dir.writeFile(.{ .sub_path = "assets/viewer.html", .data = "bundled" });
    try tmp.dir.writeFile(.{ .sub_path = "doc/viewer.html", .data = "shadow" });
    try tmp.dir.writeFile(.{ .sub_path = "doc/pics/a.png", .data = "img" });
    try tmp.dir.writeFile(.{ .sub_path = "doc/README.md", .data = "# x" });
    try tmp.dir.writeFile(.{ .sub_path = "secret.txt", .data = "no" });

    const root = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(root);

    var pane: ViewerPane = .{};
    pane.resources_dir = try std.fs.path.join(alloc, &.{ root, "assets" });
    defer alloc.free(pane.resources_dir.?);
    pane.file_path = try std.fs.path.join(alloc, &.{ root, "doc", "README.md" });
    defer alloc.free(pane.file_path.?);

    // Tier 1 wins over tier 2 for the same name: the template must never be
    // shadowed by a file that happens to sit beside the document.
    {
        const hit = pane.resolveResource(alloc, "viewer.html").?;
        defer alloc.free(hit);
        const want = try std.fs.path.join(alloc, &.{ root, "assets", "viewer.html" });
        defer alloc.free(want);
        try testing.expectEqualStrings(want, hit);
    }

    // Tier 2: a relative image beside the document.
    {
        const hit = pane.resolveResource(alloc, "pics/a.png").?;
        defer alloc.free(hit);
        const want = try std.fs.path.join(alloc, &.{ root, "doc", "pics", "a.png" });
        defer alloc.free(want);
        try testing.expectEqualStrings(want, hit);
    }

    // A DIRECTORY is not a resource. Answering with one would be a read error
    // dressed up as a hit, and the page would show a broken image with a
    // success status.
    try testing.expect(pane.resolveResource(alloc, "sub") == null);

    // The escape the guard exists for, all the way through the stat: the file
    // is really there and must still not be served.
    try testing.expect(pane.resolveResource(alloc, "../secret.txt") == null);
    try testing.expect(pane.resolveResource(alloc, "nope.png") == null);
}

test "a pane closed mid-creation leaves a token the callback can survive" {
    // The hazard the `Pending` token exists for, exercised without a runtime:
    // the pane goes away between `start` and the controller callback, and the
    // callback must find a null pane rather than write into freed memory.
    //
    // The token is built by hand here because `start` needs a host window;
    // what is under test is the ownership rule, not the window.
    const alloc = testing.allocator;
    const p = try alloc.create(Pending);
    var pane: ViewerPane = .{};
    p.* = .{ .pane = &pane, .refs = 2, .alloc = alloc };
    pane.pending = p;

    // Closing the pane clears the token and drops the pane's reference. The
    // hop still holds one, so the token is still there to be found.
    pane.deinit(alloc);
    try testing.expectEqual(@as(?*Pending, null), pane.pending);
    try testing.expectEqual(@as(u8, 1), p.refs);
    try testing.expectEqual(@as(?*ViewerPane, null), p.pane);

    // Now the late callback arrives. It must not touch the pane, and it must
    // drop the last reference — the testing allocator is the oracle for that:
    // a leak or a double free fails the test.
    try testing.expectEqual(com.S_OK, onControllerCompleted(p, com.S_OK, null));
}

test "an environment failure lands the pane on the error card" {
    // The runtime-absent path end to end, minus the window: a failed
    // environment must leave a pane that reports a failure with text to paint,
    // never one that sits in `creating` forever with a blank rectangle.
    const alloc = testing.allocator;
    const p = try alloc.create(Pending);
    var pane: ViewerPane = .{ .state = .waiting_env };
    p.* = .{ .pane = &pane, .refs = 2, .alloc = alloc };
    pane.pending = p;

    onEnvironmentReady(p, .{ .failed = .runtime_not_found });

    try testing.expectEqual(State.failed, pane.state);
    try testing.expectEqual(webview2.Failure.runtime_not_found, pane.failure.?);
    try testing.expect(pane.failure.?.message().len > 0);
    try testing.expect(pane.failure.?.hint().len > 0);

    pane.deinit(alloc);
}

/// Get a live test's ENVIRONMENT settled before any pane asks for one, and ask
/// again when the runtime merely refused us (T592). Test-only: each live
/// viewer test settles its environment here before `pane.start`, then its
/// controller with `settleLiveController` (T2155), so
/// a transient refusal is retried in all of them - not only the host floor -
/// instead of landing the pane in `.failed` and skipping the test green and
/// empty, and each phase's time is logged so a red names the phase that ran
/// long. (Measured idle: environment ~3ms, controller ~0.2s.)
///
/// `floor-lane.ps1 -Lane all` runs two lanes that each stand up a real
/// WebView2, and it used to start the second the instant the first exited -
/// into a browser tree that was still tearing down, which answers
/// `hr=0x80004005`. The wrapper now waits for that tree to be gone, and this
/// is the other end of the same fix: whatever else on the box is holding the
/// runtime busy, one refusal is not this box's answer about whether a viewer
/// can run here. A PERMANENT failure (no runtime installed, a DLL that will
/// not load) is that answer, and is taken on the first reply - retrying it
/// would only spend the deadline waiting for an installer to run itself. On
/// return the host is `.ready` or `.failed` with that considered failure.
fn settleLiveEnvironment(
    alloc: Allocator,
    host: *webview2.Host,
    who: []const u8,
) !void {
    // The policy - retry a refusal, take a permanent answer on the first
    // reply, stop at the cap - is `webview2.shouldRetryEnvironment`, which is a
    // function of values so it has tests that do not need a live runtime to
    // run (T665). This loop is its one caller.
    const max_attempts = webview2.floor_max_attempts;
    var attempt: u8 = 0;
    var timer = try std.time.Timer.start();
    while (true) {
        host.ensure();
        const env_settled = webview2.pumpUntil(host, struct {
            fn f(ctx: *const anyopaque) bool {
                const h: *const webview2.Host = @alignCast(@ptrCast(ctx));
                return h.state != .creating;
            }
        }.f);
        if (!env_settled) {
            log.err(
                "{s}: no environment within the deadline (still {s}); " ++
                    "something is probably holding the WebView2 profile",
                .{ who, @tagName(host.state) },
            );
            return error.WebView2EnvironmentTimeout;
        }
        if (host.state == .ready) break;

        const why = host.failure.?;
        attempt += 1;
        if (!webview2.shouldRetryEnvironment(why, attempt, max_attempts)) break;
        log.warn(
            "{s}: environment refused ({s}); attempt {d} of {d}, " ++
                "waiting for the runtime to settle",
            .{ who, @tagName(why), attempt, max_attempts },
        );
        host.deinit();
        host.* = webview2.Host.init(alloc);
        std.Thread.sleep(2 * std.time.ns_per_s);
    }
    log.warn("{s}: environment {s} in {d}ms", .{
        who,
        @tagName(host.state),
        timer.read() / std.time.ns_per_ms,
    });
}

/// Pump until a live test's pane has its controller (or a considered
/// `.failed`), under `webview2.controllerDeadlineNs` rather than the plain
/// hang deadline (T2155). The controller cold-starts the browser process tree,
/// which is the one live wait whose healthy time depends on the box: ~0.2s
/// idle, and past 60s once under a two-lane load, which turned the T163 popup
/// test red while it passed alone. Still bounded, still says TIMEOUT rather
/// than `expected .ready, found .creating` (T407), and logs how long it took.
fn settleLiveController(pane: *const ViewerPane, who: []const u8) !void {
    var timer = try std.time.Timer.start();
    const settled = webview2.pumpUntilWithin(pane, struct {
        fn f(ctx: *const anyopaque) bool {
            const p: *const ViewerPane = @ptrCast(@alignCast(ctx));
            return p.state != .waiting_env and p.state != .creating;
        }
    }.f, webview2.controllerDeadlineNs());
    const ms = timer.read() / std.time.ns_per_ms;
    if (!settled) {
        log.err(
            "{s}: no controller within the deadline (still {s} after {d}ms); " ++
                "something is probably holding the WebView2 profile, or the box is starved",
            .{ who, @tagName(pane.state), ms },
        );
        return error.WebView2ControllerTimeout;
    }
    log.warn("{s}: controller {s} in {d}ms", .{ who, @tagName(pane.state), ms });
}

/// Point a live test's pane at the SOURCE tree's viewer assets - byte-identical
/// to what the installer stages - instead of whatever `resourcesDir` resolves.
///
/// The test binary is not an installed ghoztty, so the walk up from the exe
/// finds no `share/`, and a Debug build then falls back to an inherited
/// `GHOSTTY_RESOURCES_DIR`: the USER's installed app, whatever layout it has
/// today. T4169: once the installer moved to versioned `app-<ver>\` folders,
/// a shell started before that install still named the old root `share\`,
/// whose `viewer\` no longer holds `viewer.html`, and T3107 went red on every
/// lane on this box while the code under test was fine. A test must not read
/// the user's install. `zig build` runs test binaries from the build root, and
/// this failing loudly if that ever changes is the point.
fn useSourceViewerAssets(pane: *ViewerPane, alloc: Allocator) !void {
    if (pane.resources_dir) |d| alloc.free(d);
    pane.resources_dir = null;
    pane.resources_dir = try std.fs.cwd().realpathAlloc(alloc, "src/viewer");
}

/// Which vendor library groups the template page has loaded (T3047), read
/// through `window.ghozttyAssetsLoaded()` as a JSON string ("markdown,sanitize").
/// `ready`, when given, is a JS expression the page must make truthy first;
/// until it does, and until the loader exists, the page answers `null` and the
/// probe asks again. Bounded at 15 s like every other live probe here.
const AssetsProbe = struct {
    done: bool = false,
    ok: bool = false,
    buf: [256]u8 = undefined,
    len: usize = 0,

    fn text(self: *const AssetsProbe) []const u8 {
        return self.buf[0..self.len];
    }

    fn onDone(p: *AssetsProbe, result: com.HRESULT, value: ?[*:0]const u16) com.HRESULT {
        p.done = true;
        p.ok = !com.failed(result);
        p.len = if (value) |v| utf16_text.toUtf8Truncating(&p.buf, std.mem.span(v)) else 0;
        return com.S_OK;
    }

    fn run(self: *AssetsProbe, alloc: Allocator, web: *iface.ICoreWebView2, msg: *w32.MSG, ready: ?[]const u8) !void {
        const Handler = com.Callback(iface.IID_ExecuteScriptCompletedHandler, AssetsProbe.onDone);
        const js = try std.fmt.allocPrint(alloc,
            \\(function () {{
            \\  if (!window.ghozttyAssetsLoaded) return null;
            \\  if (!({s})) return null;
            \\  return window.ghozttyAssetsLoaded().join(",");
            \\}})()
        , .{ready orelse "true"});
        defer alloc.free(js);
        const wide = try std.unicode.utf8ToUtf16LeAllocZ(alloc, js);
        defer alloc.free(wide);
        var t = try std.time.Timer.start();
        while (t.read() < 15 * std.time.ns_per_s) {
            self.* = .{};
            const handler = try Handler.create(alloc, self);
            defer handler.release();
            try testing.expect(web.executeScript(wide.ptr, @ptrCast(handler)));
            while (t.read() < 15 * std.time.ns_per_s and !self.done) {
                while (w32.PeekMessageW(msg, null, 0, 0, w32.PM_REMOVE) != 0) {
                    _ = w32.TranslateMessage(msg);
                    _ = w32.DispatchMessageW(msg);
                }
                std.Thread.sleep(10 * std.time.ns_per_ms);
            }
            if (self.done and self.ok and !std.mem.eql(u8, self.text(), "null")) return;
            std.Thread.sleep(50 * std.time.ns_per_ms);
        }
        try testing.expect(self.done and self.ok);
        return error.TestUnexpectedResult;
    }
};

test "host floor: a real controller on a real window, on this box" {
    // The test that proves T373's half of the undocumented ABI, the way T372
    // proved the environment's: it drives the WHOLE chain against the live
    // runtime — register the class, create a host window, wait for the shared
    // environment, wait for the controller — and then calls every slot the
    // pane depends on and reads the value BACK through its getter. A vtable
    // slot in the wrong position cannot survive a round trip.
    //
    // On a box with no runtime the chain lands in `.failed` with an error
    // card, which is the correct answer there; the test asserts that instead
    // and says so loudly (a quiet skip is a test reporting success for work it
    // never did — T372's lesson).
    const alloc = testing.allocator;

    // Never against the user's own browser profile (T430): a test lane that
    // shares `%LOCALAPPDATA%\ghoztty\EBWebView-debug` with a live debug Ghoztty
    // contends with the user's browser process tree for it.
    var test_profile = try webview2.TestProfile.begin(alloc);
    defer test_profile.end();

    // WebView2 wants an apartment on the calling thread; the app initializes
    // one at startup, the test harness has not.
    _ = w32.CoInitializeEx(null, w32.COINIT_APARTMENTTHREADED);

    const hinstance = w32.GetModuleHandleW(null);
    // The class may already be registered by another test in this binary;
    // a zero atom with an "already exists" error is not a failure.
    _ = registerClass(hinstance);
    defer _ = w32.UnregisterClassW(CLASS_NAME, hinstance);

    // A hidden top-level parent, so the pane's host window has somewhere to be
    // a child of without an App or a Window.
    const parent_class = std.unicode.utf8ToUtf16LeStringLiteral("GhozttyViewerTestParent");
    const pc = w32.WNDCLASSEXW{
        .cbSize = @sizeOf(w32.WNDCLASSEXW),
        .style = 0,
        .lpfnWndProc = &w32.DefWindowProcW,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = hinstance,
        .hIcon = null,
        .hCursor = null,
        .hbrBackground = null,
        .lpszMenuName = null,
        .lpszClassName = parent_class,
        .hIconSm = null,
    };
    _ = w32.RegisterClassExW(&pc);
    defer _ = w32.UnregisterClassW(parent_class, hinstance);

    const parent = w32.CreateWindowExW(
        0,
        parent_class,
        std.unicode.utf8ToUtf16LeStringLiteral("viewer test"),
        w32.WS_OVERLAPPEDWINDOW,
        0,
        0,
        800,
        600,
        null,
        null,
        hinstance,
        null,
    ) orelse return error.Win32Error;
    defer _ = w32.DestroyWindow(parent);

    var host = webview2.Host.init(alloc);
    defer host.deinit();

    // The skip branch further down still exists and still means what it meant:
    // after this, `.failed` is a considered verdict rather than a race.
    try settleLiveEnvironment(alloc, &host, "host floor");

    var pane: ViewerPane = .{};
    defer pane.deinit(alloc);
    // `create` is what normally mints this, and this test builds the pane by
    // hand — without it the pane's id is a row of NULs, which the log lines
    // below would have to have an opinion about.
    {
        var id_bytes: [16]u8 = undefined;
        std.crypto.random.bytes(&id_bytes);
        _ = pane_id_mod.format(&pane.pane_id, id_bytes);
    }
    try pane.createHostWindow(hinstance, parent, .{ .left = 0, .top = 0, .right = 640, .bottom = 480 });
    pane.start(alloc, &host);

    try useSourceViewerAssets(&pane, alloc);

    // Both completed handlers arrive on THIS thread's message loop, so the
    // test has to be one. Bounded: a hang would wedge the lane, and a silent
    // timeout would make the test green and empty.
    var msg: w32.MSG = undefined;
    try settleLiveController(&pane, "host floor");

    if (pane.state == .failed) {
        // Name WHICH kind, so a reader of the lane log can tell "this box has
        // no WebView2" from "the runtime would not start, three times running"
        // — the second is the shape T592 was filed over and it is worth
        // chasing; the first is simply the answer here.
        const why = pane.failure.?;
        if (why.isTransient()) {
            log.warn(
                "SKIPPED live controller test: the runtime refused to start ({s}) " ++
                    "even after retries - suspect something else on this box holding " ++
                    "a WebView2 profile (T592)",
                .{@tagName(why)},
            );
        } else {
            log.warn(
                "SKIPPED live controller test, no usable runtime: {s}",
                .{@tagName(why)},
            );
        }
        // The failure path is still a real assertion: whatever went wrong, the
        // pane must be able to PAINT it rather than sit blank.
        try testing.expect(pane.failure.?.message().len > 0);
        try testing.expect(error_card.layout(640, 480, pane.scale) != null);
        return;
    }
    try testing.expectEqual(State.ready, pane.state);
    const c = pane.controller.?;
    // Loud on the success path too, for the same reason T372's is: "78 tests
    // passed" cannot tell you whether this one talked to a browser process or
    // took the skip, and the difference is the entire value of the test.
    log.warn("live controller ready on hwnd={?} scale={d}", .{ pane.hwnd, pane.scale });

    // Bounds: the pane sized the controller to its host window's CLIENT area,
    // in the host's own coordinates. `put_Bounds` takes the RECT by value, so
    // this round trip is also the proof that the aggregate is passed the way
    // the callee reads it.
    const b = c.bounds().?;
    try testing.expectEqual(@as(i32, 0), b.left);
    try testing.expectEqual(@as(i32, 640), b.right);
    try testing.expectEqual(@as(i32, 480), b.bottom);
    // The top is the nav band, not zero: the bar is part of every viewer
    // pane's frame from its first layout, so the content is INSET below it
    // rather than covered (T1185). That the number is the layout's own
    // `bar_h` is the point — the reserve and the paint read the same source.
    const band = nav_layout.Layout.init(pane.scale, 640, pane.nav.?.shown()).bar_h;
    try testing.expectEqual(band, b.top);

    // ...and it tracks a resize, which is the path every divider drag takes.
    _ = w32.MoveWindow(pane.hwnd.?, 0, 0, 320, 200, 1);
    pane.syncBounds();
    const b2 = c.bounds().?;
    try testing.expectEqual(@as(i32, 320), b2.right);
    try testing.expectEqual(@as(i32, 200), b2.bottom);

    // Visibility mirrors the pane's.
    try testing.expectEqual(@as(?bool, true), c.isVisible());
    pane.setVisible(false);
    try testing.expectEqual(@as(?bool, false), c.isVisible());
    pane.setVisible(true);

    // DPI: the pane owns the scale, so monitor detection must be OFF and the
    // scale must be the one the pane pushed — the two halves of design §4.
    const c3 = c.queryV3().?;
    defer c3.release();
    try testing.expectEqual(@as(?bool, false), c3.shouldDetectMonitorScaleChanges());
    try testing.expectApproxEqAbs(
        @as(f64, pane.scale),
        c3.rasterizationScale().?,
        0.001,
    );

    // Dark mode: revision 13's profile is where `prefers-color-scheme` comes
    // from, and it is the one interface here declared as "105 slots we never
    // call, then get_Profile" — so reading the value back is what proves that
    // count is right.
    const web = c.coreWebView().?;
    defer web.release();
    const v13 = web.queryV13().?;
    defer v13.release();
    const profile = v13.profile().?;
    defer profile.release();
    pane.setColorScheme(true);
    try testing.expectEqual(iface.PreferredColorScheme.dark, profile.preferredColorScheme().?);
    pane.setColorScheme(false);
    try testing.expectEqual(iface.PreferredColorScheme.light, profile.preferredColorScheme().?);

    // MoveFocus into a view that is not in a foreground window can legitimately
    // refuse, so this asserts only that the call reaches the runtime and comes
    // back — the crash a wrong slot index would produce is the real oracle.
    _ = c.moveFocus(.programmatic);
    c.notifyParentWindowPositionChanged();

    // T374's two new slots, round-tripped the same way.
    //
    // `add_NewWindowRequested` (slot 44, the far side of the 38-slot opaque
    // block) already ran inside `adoptController`; a handler recorded here is
    // the runtime saying it accepted the subscription. A wrong index would have
    // called `Stop` or `GoForward` with two pointers instead.
    try testing.expect(pane.new_window_handler != null);

    // T383's `add_DocumentTitleChanged` (46), same argument: a recorded handler
    // is the runtime saying it accepted a subscription at that index. The slot
    // one before it is `remove_NewWindowRequested`, whose signature takes a
    // TOKEN rather than a handler — subscribing there would hand it a pointer
    // as if it were an i64.
    try testing.expect(pane.title_handler != null);

    // ------------------------------------------------------------------
    // T374/T90e: navigation, and the whole file-mode chain behind it
    // ------------------------------------------------------------------
    //
    // `Navigate` (slot 5) is only verifiable by reading something back:
    // navigating at the WRONG slot can still return S_OK, and the page not
    // moving is the only thing that says so.
    //
    // T374 pointed this at a local `.html` file and read `get_Source` back.
    // T90e makes that destination FILE mode, so the source is now the bundled
    // template — and the oracle moves to something much stronger. A markdown
    // file with two headings, opened here, comes back as `pane.headings` only
    // if EVERY link in the chain ran:
    //
    //   * `AddWebResourceRequestedFilter` (57) + `add_WebResourceRequested`
    //     (55) intercepted a request for an origin that does not resolve in
    //     DNS, so a miss is a hard failure and not a slow network;
    //   * `CreateWebResourceResponse` (environment slot 4) built a body from a
    //     rewound `IStream`, four times over — the document, its CSS, its
    //     vendored markdown-it, and `viewer.js`;
    //   * the 3-tier resolver found all four under the bundled assets;
    //   * `add_NavigationCompleted` (15) fired;
    //   * `ExecuteScript` (29) ran `window.__viewer.setMarkdown` with the file
    //     escaped as a JS literal;
    //   * and the page rendered it and posted its headings back up T375's
    //     bridge.
    //
    // A wrong slot index anywhere in that list produces silence, which is why
    // the assertion is on CONTENT arriving. None of it needs a network.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{
        .sub_path = "t90e.md",
        .data = "# Alpha\n\nsome text\n\n## Beta\n",
    });
    try tmp.dir.writeFile(.{ .sub_path = "t90e.zig", .data = "const x = 1;\n" });
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    const md_path = try std.fs.path.join(alloc, &.{ dir_path, "t90e.md" });
    defer alloc.free(md_path);

    try pane.navigate(alloc, md_path);
    try testing.expectEqual(content.Mode.markdown, pane.mode);

    var nav_timer = try std.time.Timer.start();
    while (nav_timer.read() < 30 * std.time.ns_per_s and pane.headings.len < 2) {
        while (w32.PeekMessageW(&msg, null, 0, 0, w32.PM_REMOVE) != 0) {
            _ = w32.TranslateMessage(&msg);
            _ = w32.DispatchMessageW(&msg);
        }
        std.Thread.sleep(10 * std.time.ns_per_ms);
    }
    log.warn("file mode: headings={d}", .{pane.headings.len});
    try testing.expectEqual(@as(usize, 2), pane.headings.len);
    try testing.expectEqualStrings("Alpha", pane.headings[0].text);
    try testing.expectEqualStrings("Beta", pane.headings[1].text);

    // T3047: the template loads a vendor library only when a render asks for
    // it. A document with no fenced code needs the parser and the sanitizer
    // and never highlight.js.
    {
        var probe: AssetsProbe = .{};
        try probe.run(alloc, web, &msg, null);
        log.warn("T3047 markdown pane assets: {s}", .{probe.text()});
        try testing.expectEqualStrings("\"markdown,sanitize\"", probe.text());
    }

    // And the page really did load the TEMPLATE rather than the file: a
    // file-mode pane never navigates Chromium at the document itself, which is
    // what stops markdown from rendering as raw text.
    {
        const raw = web.sourceRaw();
        try testing.expect(raw != null);
        defer w32.CoTaskMemFree(@ptrCast(raw.?));
        const utf8 = try std.unicode.utf16LeToUtf8Alloc(alloc, std.mem.span(raw.?));
        defer alloc.free(utf8);
        try testing.expectEqualStrings(content.page_url, utf8);
    }

    // The pane recorded the place it was SENT, which is what `+list --json`'s
    // `url` and the session manifest read. `home_location` is the FIRST
    // location and does not move with it.
    try testing.expectEqualStrings(md_path, pane.location.?);
    try testing.expectEqualStrings(md_path, pane.home_location.?);

    // T383: a file pane is named by its file, and stays that way. The template
    // it actually loaded has a `<title>` of its own, and `DocumentTitleChanged`
    // has certainly fired by now (the document rendered) — so this assertion is
    // the file-mode GUARD, not just the fallback: without it the tab would read
    // whatever the bundled renderer calls itself.
    try testing.expectEqualStrings("t90e.md", pane.title.?);

    // ------------------------------------------------------------------
    // T386: the page's fonts, measured rather than asserted from the CSS
    // ------------------------------------------------------------------
    //
    // The bundled sheet and the selection toolbar both used to name macOS-only
    // families with a GENERIC keyword behind them, so on Windows they landed on
    // Arial while the chrome around them stayed Segoe UI. Reading the stack
    // back out of the stylesheet only proves what we typed; what matters is
    // which face the font matcher picks HERE, and that is measurable: two
    // strings set in different families measure to different widths on a
    // canvas. So the page measures the real stacks against Arial (the generic
    // sans-serif's answer on Windows) and against the Segoe families.
    //
    // The assertion is deliberately "not Arial, and one of the Segoe faces"
    // rather than "exactly Segoe UI": `system-ui` may resolve to Segoe UI
    // Variable Text on Windows 11, which is the RIGHT answer and would fail an
    // equality check against plain Segoe UI.
    {
        const Probe = struct {
            done: bool = false,
            ok: bool = false,
            text: [256]u8 = undefined,
            len: usize = 0,

            fn onDone(p: *@This(), result: com.HRESULT, value: ?[*:0]const u16) com.HRESULT {
                p.done = true;
                p.ok = !com.failed(result);
                if (value) |v| {
                    const span = std.mem.span(v);
                    // Bounded (T990): the probe's value is whatever the page
                    // handed back, and `p.text` is a fixed 256 bytes.
                    p.len = utf16_text.toUtf8Truncating(&p.text, span);
                }
                return com.S_OK;
            }
        };
        const ProbeHandler = com.Callback(iface.IID_ExecuteScriptCompletedHandler, Probe.onDone);

        // One measurement helper, then: the toolbar's stack, the document
        // body's COMPUTED stack (so the vendored sheet's variable really did
        // get overridden), Arial, and the Segoe faces.
        const js =
            \\(function () {
            \\  var c = document.createElement("canvas").getContext("2d");
            \\  function w(f) { c.font = "16px " + f; return c.measureText("Quote Copy Segoe 12345"); }
            \\  function width(f) { return w(f).width; }
            \\  var toolbar = 'system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif';
            \\  var body = getComputedStyle(document.querySelector(".markdown-body")).fontFamily;
            \\  var arial = width("Arial");
            \\  function segoe(f) {
            \\    return width(f) === width('"Segoe UI"') ||
            \\      width(f) === width('"Segoe UI Variable Text"') ||
            \\      width(f) === width('"Segoe UI Variable"');
            \\  }
            \\  return [
            \\    width(toolbar) !== arial, segoe(toolbar),
            \\    width(body) !== arial, segoe(body)
            \\  ].join(",");
            \\})()
        ;
        const wide = try std.unicode.utf8ToUtf16LeAllocZ(alloc, js);
        defer alloc.free(wide);

        var probe: Probe = .{};
        const handler = try ProbeHandler.create(alloc, &probe);
        defer handler.release();
        try testing.expect(web.executeScript(wide.ptr, @ptrCast(handler)));

        var probe_timer = try std.time.Timer.start();
        while (probe_timer.read() < 15 * std.time.ns_per_s and !probe.done) {
            while (w32.PeekMessageW(&msg, null, 0, 0, w32.PM_REMOVE) != 0) {
                _ = w32.TranslateMessage(&msg);
                _ = w32.DispatchMessageW(&msg);
            }
            std.Thread.sleep(10 * std.time.ns_per_ms);
        }
        try testing.expect(probe.done);
        try testing.expect(probe.ok);
        // ExecuteScript hands back the result as JSON, so a string comes
        // quoted. Loud on success as well as failure: "the fonts are right" is
        // the whole point of the test and cannot be read off a pass count.
        log.warn("font probe: {s}", .{probe.text[0..probe.len]});
        try testing.expectEqualStrings("\"true,true,true,true\"", probe.text[0..probe.len]);
    }

    // ------------------------------------------------------------------
    // T1885: on a glass sheet the page is see-through and the host paints
    // the sheet
    // ------------------------------------------------------------------
    //
    // Mac's oracle is the page's own computed background (PaneSidebar's
    // `pane-glass|rgba(0, 0, 0, 0)|...`), read the same way here: the class
    // reached the document AND the template's sheet honoured it. The web
    // view's own background must be clear too, or the page is transparent
    // over an opaque white the runtime paints beneath it.
    {
        const Probe = struct {
            done: bool = false,
            ok: bool = false,
            text: [256]u8 = undefined,
            len: usize = 0,

            fn onDone(p: *@This(), result: com.HRESULT, value: ?[*:0]const u16) com.HRESULT {
                p.done = true;
                p.ok = !com.failed(result);
                if (value) |v| p.len = utf16_text.toUtf8Truncating(&p.text, std.mem.span(v));
                return com.S_OK;
            }
        };
        const ProbeHandler = com.Callback(iface.IID_ExecuteScriptCompletedHandler, Probe.onDone);
        const js = std.unicode.utf8ToUtf16LeStringLiteral(
            \\[document.documentElement.classList.contains('pane-glass'),
            \\ getComputedStyle(document.documentElement).backgroundColor,
            \\ getComputedStyle(document.body).backgroundColor,
            \\ getComputedStyle(document.querySelector('.markdown-body')).backgroundColor].join('|')
        );
        const desk_palette = @import("desk_palette.zig");
        const page_probe = struct {
            fn run(a: Allocator, w: *iface.ICoreWebView2, m: *w32.MSG, script: [*:0]const u16, out: *Probe) !void {
                out.* = .{};
                const handler = try ProbeHandler.create(a, out);
                defer handler.release();
                try testing.expect(w.executeScript(script, @ptrCast(handler)));
                var t = try std.time.Timer.start();
                while (t.read() < 15 * std.time.ns_per_s and !out.done) {
                    while (w32.PeekMessageW(m, null, 0, 0, w32.PM_REMOVE) != 0) {
                        _ = w32.TranslateMessage(m);
                        _ = w32.DispatchMessageW(m);
                    }
                    std.Thread.sleep(10 * std.time.ns_per_ms);
                }
                try testing.expect(out.done and out.ok);
            }
        }.run;

        // The OS says light; the terminal background under the sheet is dark.
        pane.setColorScheme(false);
        const spec: pane_elevation.GlassBackdrop = .{
            .rect = .{ 40, 30, 360, 230 },
            .full_w = 800,
            .full_h = 600,
            .palette = desk_palette.Palette.forWindow(null, color_math.isLight(pane.bg)),
        };
        pane.setGlassBackdrop(spec);
        try testing.expect(pane.drawsOnGlass());
        try testing.expectEqual(@as(?u8, 0), if (c3.defaultBackgroundColor()) |col| col.a else null);

        var probe: Probe = .{};
        try page_probe(alloc, web, &msg, js, &probe);
        log.warn("glass page probe: {s}", .{probe.text[0..probe.len]});
        try testing.expectEqualStrings(
            "\"true|rgba(0, 0, 0, 0)|rgba(0, 0, 0, 0)|rgba(0, 0, 0, 0)\"",
            probe.text[0..probe.len],
        );

        // Ink follows the sheet, not the OS: a light OS over the dark default
        // terminal would otherwise be dark text on a dark sheet.
        const sheet_scheme: iface.PreferredColorScheme = if (color_math.isLight(pane.bg)) .light else .dark;
        try testing.expectEqual(sheet_scheme, profile.preferredColorScheme().?);
        // The card's corners and rim are the sheet's tint, like a terminal's.
        try testing.expectEqual(pane.bg, pane.cardColors().fill);

        // The host's pixels are the sheet over its slice of the desk, exactly
        // as `glassSheetRegion` lays it - photographed through `paint` into a
        // DIB, the way WM_PRINTCLIENT would.
        {
            const sw: i32 = 320;
            const sh: i32 = 200;
            const screen = w32.GetDC(null) orelse return error.Win32Error;
            defer _ = w32.ReleaseDC(null, screen);
            const dib = Dib32.create(screen, sw, sh) orelse return error.Win32Error;
            defer dib.destroy();
            pane.paint(dib.dc, sw, sh);
            const want = try alloc.alloc(u32, sw * sh);
            defer alloc.free(want);
            pane_elevation.glassSheetRegion(want, sw, sh, spec.rect[0], spec.rect[1], spec.full_w, spec.full_h, spec.palette, pane.bg, spec.sheet);
            for ([_]usize{ 0, sw - 1, @as(usize, sw) * (sh / 2) + sw / 2, @as(usize, sw) * sh - 1 }) |i| {
                try testing.expectEqual(want[i], dib.pixels[i] & 0x00FFFFFF);
            }
            // And the sheet is not a flat fill: the desk runs through it.
            try testing.expect(want[0] != want[@as(usize, sw) * sh - 1]);

            // A thinner sheet is honoured too (the T2086 mechanism, which
            // nothing sets per pane since T2281; T2293 removes it).
            var thin = spec;
            thin.sheet = .{ .t = 0.15 };
            pane.setGlassBackdrop(thin);
            pane.paint(dib.dc, sw, sh);
            const thin_want = try alloc.alloc(u32, sw * sh);
            defer alloc.free(thin_want);
            pane_elevation.glassSheetRegion(thin_want, sw, sh, thin.rect[0], thin.rect[1], thin.full_w, thin.full_h, thin.palette, pane.bg, thin.sheet);
            const mid = @as(usize, sw) * (sh / 2) + sw / 2;
            try testing.expectEqual(thin_want[mid], dib.pixels[mid] & 0x00FFFFFF);
            try testing.expect(thin_want[mid] != want[mid]);
            pane.setGlassBackdrop(spec);

            // T3041: the buffer is kept - a second whole paint grows nothing
            // - and a part of the client is laid with the same pixels a
            // whole paint puts there, and nothing outside it is touched.
            pane.paint(dib.dc, sw, sh);
            const before = glass_cost;
            pane.paint(dib.dc, sw, sh);
            try testing.expectEqual(before.allocs, glass_cost.allocs);
            try testing.expectEqual(before.pixels + @as(u64, @intCast(sw * sh)), glass_cost.pixels);
            @memset(dib.pixels, 0x00123456);
            const part: w32.RECT = .{ .left = 50, .top = 40, .right = 170, .bottom = 120 };
            pane.paintRect(dib.dc, sw, sh, part);
            try testing.expectEqual(before.allocs, glass_cost.allocs);
            for ([_][2]i32{ .{ 50, 40 }, .{ 169, 119 }, .{ 100, 80 } }) |xy| {
                const i: usize = @intCast(xy[1] * sw + xy[0]);
                try testing.expectEqual(want[i], dib.pixels[i] & 0x00FFFFFF);
            }
            for ([_][2]i32{ .{ 49, 40 }, .{ 170, 80 }, .{ 100, 39 }, .{ 100, 120 }, .{ 0, 0 } }) |xy| {
                const i: usize = @intCast(xy[1] * sw + xy[0]);
                try testing.expectEqual(@as(u32, 0x00123456), dib.pixels[i] & 0x00FFFFFF);
            }
            // T3310: a pane painted much smaller than its buffer gives the
            // excess back, and a partial paint of it does not reallocate.
            const big = pane.glass_buf.len;
            try testing.expect(big >= @as(usize, @intCast(sw * sh)));
            const half_w = @divTrunc(sw, 2);
            const half_h = @divTrunc(sh, 2);
            pane.paint(dib.dc, half_w, half_h);
            const small = pane.glass_buf.len;
            try testing.expect(small < big);
            try testing.expect(small >= @as(usize, @intCast(half_w * half_h)));
            const shrunk_allocs = glass_cost.allocs;
            pane.paintRect(dib.dc, half_w, half_h, .{ .left = 2, .top = 2, .right = 12, .bottom = 12 });
            try testing.expectEqual(shrunk_allocs, glass_cost.allocs);
            try testing.expectEqual(small, pane.glass_buf.len);
            // Hidden, nothing paints the sheet, so its pixels go; shown, the
            // next paint grows them back.
            pane.setVisible(false);
            try testing.expectEqual(@as(usize, 0), pane.glass_buf.len);
            pane.setVisible(true);
            pane.paint(dib.dc, sw, sh);
            try testing.expect(pane.glass_buf.len >= @as(usize, @intCast(sw * sh)));
            // Off glass the sheet's pixels go.
            pane.setGlassBackdrop(null);
            try testing.expectEqual(@as(usize, 0), pane.glass_buf.len);
            pane.setGlassBackdrop(spec);
        }

        // The nav bar is the chrome colour as a material over that same
        // slice (T1916), photographed through its own WM_PRINTCLIENT; the
        // card paint draws its corners the same way.
        try testing.expect(pane.cardColors().head_glass);
        const nav_row = struct {
            fn shot(a: Allocator, nav: *ViewerNavBar) ![]u32 {
                var nr: w32.RECT = undefined;
                if (w32.GetClientRect(nav.hwnd, &nr) == 0) return error.Win32Error;
                const nw = nr.right - nr.left;
                const nh = nr.bottom - nr.top;
                if (nw <= 0 or nh <= 0) return error.Win32Error;
                const screen = w32.GetDC(null) orelse return error.Win32Error;
                defer _ = w32.ReleaseDC(null, screen);
                const dib = Dib32.create(screen, nw, nh) orelse return error.Win32Error;
                defer dib.destroy();
                _ = w32.SendMessageW(nav.hwnd, w32.WM_PRINTCLIENT, @intFromPtr(dib.dc), 0);
                // The top row: above the field and every glyph, all band.
                const row = try a.alloc(u32, @intCast(nw));
                for (row, dib.pixels[0..@intCast(nw)]) |*o, p| o.* = p & 0x00FFFFFF;
                return row;
            }
        }.shot;
        {
            const nav = pane.nav.?;
            const got = try nav_row(alloc, nav);
            defer alloc.free(got);
            const want = try alloc.alloc(u32, got.len);
            defer alloc.free(want);
            pane_elevation.glassHeadRegion(want, got.len, 1, spec.rect[0], spec.rect[1], spec.full_w, spec.full_h, spec.palette, pane.bg, nav.bar_rgb, spec.sheet);
            for ([_]usize{ 0, got.len / 2, got.len - 1 }) |i| {
                try testing.expectEqual(want[i], got[i]);
            }
            const solid: u32 = (@as(u32, nav.bar_rgb.r) << 16) | (@as(u32, nav.bar_rgb.g) << 8) | nav.bar_rgb.b;
            try testing.expect(got[0] != solid);
            log.warn("glass nav band: x0=0x{X:0>6} mid=0x{X:0>6} solid=0x{X:0>6}", .{ got[0], got[got.len / 2], solid });
        }

        // T2767: inside a window-edge drag the bar window steps aside and the
        // host paints its band. The host's band must be the bar's own pixels,
        // every one of them, and the window must be back at its rect, shown,
        // once the size loop ends. (The host is never shown here, so the
        // window's own WS_VISIBLE bit is read rather than IsWindowVisible.)
        {
            const nav = pane.nav.?;
            const host_w = pane.hwnd.?;
            var hr: w32.RECT = undefined;
            if (w32.GetClientRect(host_w, &hr) == 0) return error.Win32Error;
            const hw = hr.right - hr.left;
            const hh = hr.bottom - hr.top;
            const bh = nav_layout.Layout.init(pane.scale, hw, nav.shown()).bar_h;
            try testing.expect(hw > 0 and bh > 0 and hh >= bh);
            const screen = w32.GetDC(null) orelse return error.Win32Error;
            defer _ = w32.ReleaseDC(null, screen);
            const own = Dib32.create(screen, hw, bh) orelse return error.Win32Error;
            defer own.destroy();
            _ = w32.SendMessageW(nav.hwnd, w32.WM_PRINTCLIENT, @intFromPtr(own.dc), 0);

            const shownBit = struct {
                fn on(h: w32.HWND) bool {
                    return (@as(u32, @bitCast(w32.GetWindowLongW(h, w32.GWL_STYLE))) & w32.WS_VISIBLE_STYLE) != 0;
                }
            }.on;
            try testing.expect(shownBit(nav.hwnd));
            pane.in_size_loop = true;
            pane.syncBounds();
            try testing.expect(nav.deferred);
            try testing.expect(!shownBit(nav.hwnd));

            const host_px = Dib32.create(screen, hw, hh) orelse return error.Win32Error;
            defer host_px.destroy();
            _ = w32.SendMessageW(host_w, w32.WM_PRINTCLIENT, @intFromPtr(host_px.dc), 0);
            const n: usize = @intCast(hw * bh);
            var diffs: usize = 0;
            for (own.pixels[0..n], host_px.pixels[0..n]) |op, hp| {
                if ((op & 0x00FFFFFF) != (hp & 0x00FFFFFF)) diffs += 1;
            }
            log.warn("T2767 deferred host_px: {d}x{d} px, {d} differ from the bar's own paint", .{ hw, bh, diffs });
            try testing.expectEqual(@as(usize, 0), diffs);

            pane.settleMove();
            try testing.expect(!nav.deferred);
            try testing.expect(shownBit(nav.hwnd));
            var nr: w32.RECT = undefined;
            if (w32.GetClientRect(nav.hwnd, &nr) == 0) return error.Win32Error;
            try testing.expectEqual(hw, nr.right - nr.left);
            try testing.expectEqual(bh, nr.bottom - nr.top);

            // T2838/T2922: the bounds sync a live layout batch held (a
            // divider drag, a fold glide) hides the bar and has the host
            // paint its band, as a window-edge drag does (T2767) - the same
            // pixels, painted in that pass; settling brings the window back
            // at its rect. An ordinary sync owes nothing and hides nothing.
            try testing.expect(!pane.in_size_loop);
            pane.syncBounds();
            try testing.expect(!nav.tip_owed);
            try testing.expect(!nav.deferred);
            pane.syncBoundsLive();
            try testing.expect(!pane.live_layout);
            try testing.expect(nav.deferred);
            try testing.expect(!shownBit(nav.hwnd));
            {
                const live_px = Dib32.create(screen, hw, hh) orelse return error.Win32Error;
                defer live_px.destroy();
                _ = w32.SendMessageW(host_w, w32.WM_PRINTCLIENT, @intFromPtr(live_px.dc), 0);
                var live_diffs: usize = 0;
                for (own.pixels[0..n], live_px.pixels[0..n]) |op, hp| {
                    if ((op & 0x00FFFFFF) != (hp & 0x00FFFFFF)) live_diffs += 1;
                }
                try testing.expectEqual(@as(usize, 0), live_diffs);
            }
            nav.settle();
            try testing.expect(!nav.deferred);
            try testing.expect(!nav.tip_owed);
            try testing.expect(shownBit(nav.hwnd));
        }

        // What the browser's windows under the host are, for the record: the
        // sheet is laid under them on the strength of WebView2 showing the
        // host's pixels through a clear background.
        {
            var browser_windows: usize = 0;
            var child = w32.GetWindow(pane.hwnd.?, w32.GW_CHILD);
            while (child) |ch| : (child = w32.GetWindow(ch, w32.GW_HWNDNEXT)) {
                var cls: [64]u16 = undefined;
                const n: usize = @intCast(@max(w32.GetClassNameW(ch, &cls, cls.len), 0));
                var cls8: [128]u8 = undefined;
                const cl = utf16_text.toUtf8Truncating(&cls8, cls[0..n]);
                const own = isOwnChrome(ch);
                log.warn("glass host child class={s} own_chrome={} exstyle=0x{X:0>8}", .{
                    cls8[0..cl],
                    own,
                    w32.GetWindowLongW(ch, w32.GWL_EXSTYLE),
                });
                // The browser's window is the one the sheet must reach
                // under, so it must never be cut out of the DC.
                if (std.mem.startsWith(u8, cls8[0..cl], "Chrome_")) {
                    try testing.expect(!own);
                    browser_windows += 1;
                } else try testing.expect(own);
            }
            try testing.expect(browser_windows >= 1);
            // Must not trip over any of them. What it lays down cannot be
            // read back here: this parent is never shown, so its surface
            // holds nothing (measured: a paint and a read through one DC
            // came back black) - the on-screen check is a follow-up.
            pane.paintUnderPage(null);
        }

        // Off glass again: the class goes, the page is opaque again, and the
        // OS scheme is back.
        pane.setGlassBackdrop(null);
        try testing.expect(!pane.drawsOnGlass());
        try testing.expectEqual(@as(?u8, 0xFF), if (c3.defaultBackgroundColor()) |col| col.a else null);
        try page_probe(alloc, web, &msg, js, &probe);
        log.warn("solid page probe: {s}", .{probe.text[0..probe.len]});
        try testing.expect(std.mem.startsWith(u8, probe.text[0..probe.len], "\"false|"));
        try testing.expect(!std.mem.endsWith(u8, probe.text[0..probe.len], "|rgba(0, 0, 0, 0)\""));
        try testing.expectEqual(iface.PreferredColorScheme.light, profile.preferredColorScheme().?);
        // And the nav bar is a solid band again (T1916).
        try testing.expect(!pane.cardColors().head_glass);
        {
            const nav = pane.nav.?;
            const got = try nav_row(alloc, nav);
            defer alloc.free(got);
            const solid: u32 = (@as(u32, nav.bar_rgb.r) << 16) | (@as(u32, nav.bar_rgb.g) << 8) | nav.bar_rgb.b;
            for ([_]usize{ 0, got.len / 2, got.len - 1 }) |i| try testing.expectEqual(solid, got[i]);
        }
    }

    // ------------------------------------------------------------------
    // T160: the table-of-contents card rides the same chain
    // ------------------------------------------------------------------
    //
    // Two headings arrived, so the pane built its native card. Which
    // PRESENTATION it is in depends on the pane's width in DIP, which depends
    // on this monitor's scale — so both layouts are driven explicitly by
    // resizing the host window rather than asserting whichever one 640px
    // happens to land on here.
    try testing.expect(pane.toc != null);
    const toc_panel = pane.toc.?;

    // Wide: >= 720 DIP puts the card in a left gutter — visible with no
    // toggle — and reserves the page gutter (the card's left margin plus the
    // card, one number; the document's own padding supplies the gap).
    {
        const wide_px: i32 = @intFromFloat(@ceil(760.0 * pane.scale));
        _ = w32.MoveWindow(pane.hwnd.?, 0, 0, wide_px, 480, 1);
        pane.syncBounds();
        try testing.expectEqual(toc_layout.Mode.gutter, pane.toc_mode);
        try testing.expect(shownByStyle(toc_panel.hwnd));
        // The width preference is live and inside its draggable range
        // (whatever a previous session persisted).
        try testing.expect(pane.toc_width_dip >= toc_layout.card_min_dip);
        try testing.expect(pane.toc_width_dip <= toc_layout.card_max_dip);
        var wr: w32.RECT = undefined;
        try testing.expect(w32.GetClientRect(pane.hwnd.?, &wr) != 0);
        const pane_w_dip = @as(f32, @floatFromInt(wr.right - wr.left)) / pane.scale;
        try testing.expectEqual(
            toc_layout.gutterCssWidth(toc_layout.clampWidth(pane.toc_width_dip, pane_w_dip)),
            pane.toc_gutter_css,
        );
    }

    // Narrow: below 720 DIP the card becomes an overlay — closed until the
    // chrome bar's contents button opens it — and the page gutter is
    // released. The switch followed the pane width LIVE, off one resize.
    {
        const narrow_px: i32 = @intFromFloat(@floor(500.0 * pane.scale));
        _ = w32.MoveWindow(pane.hwnd.?, 0, 0, narrow_px, 480, 1);
        pane.syncBounds();
        try testing.expectEqual(toc_layout.Mode.compact, pane.toc_mode);
        try testing.expect(!shownByStyle(toc_panel.hwnd));
        try testing.expectEqual(@as(f32, 0), pane.toc_gutter_css);
        // The bar gained its contents toggle (its band is the card's only
        // opener in this layout)...
        try testing.expect(pane.nav.?.show_contents);
        // ...which slides the card in.
        pane.toggleTOCPanel();
        try testing.expect(pane.toc_open);
        // T2764: on the composition path (the default) the slide is declared
        // to the compositor and its visual IS the card, so the card's window
        // waits hidden at its resting place until the slide ends; the stepped
        // path shows the window and moves it.
        const on_comp = gl_comp_present.enabled() and
            !std.process.hasNonEmptyEnvVarConstant("GHOZTTY_DEBUG_TOC_SLIDE_STEPPED");
        if (on_comp) {
            try testing.expect(toc_panel.slidingOnCompositor());
            try testing.expect(!shownByStyle(toc_panel.hwnd));
            try testing.expectEqual(@as(u32, 0), toc_panel.comp_failures);
            // T3040: the slide's host draws on the process's D3D11 device
            // (T2968's cache), not one of the card's own - unless the A/B
            // knob turned sharing off.
            const held = toc_panel.compHost() orelse return error.TestExpectedCompHost;
            const shared_off = if (std.process.getEnvVarOwned(alloc, "GHOZTTY_COMP_SHARED_DEVICE")) |raw| blk: {
                defer alloc.free(raw);
                break :blk !gl_comp_present.sharedDeviceWanted(raw);
            } else |_| false;
            try testing.expectEqual(!shared_off, held.shared);
        } else {
            try testing.expect(shownByStyle(toc_panel.hwnd));
        }
        const comp_slides_before = toc_panel.comp_slides;

        // A FAST double-toggle lands in the state the last toggle asked for
        // (T543). The slide is one number walking toward its target, so
        // reversing mid-flight resumes from where the card actually is —
        // there is no end-of-animation state left to read back and get wrong.
        try testing.expect(toc_panel.sliding());
        pane.toggleTOCPanel(); // shut, mid-slide...
        try testing.expect(!pane.toc_open);
        pane.toggleTOCPanel(); // ...and open again, still mid-slide
        try testing.expect(pane.toc_open);
        var flip_timer = try std.time.Timer.start();
        while (flip_timer.read() < 5 * std.time.ns_per_s and toc_panel.sliding()) {
            while (w32.PeekMessageW(&msg, null, 0, 0, w32.PM_REMOVE) != 0) {
                _ = w32.TranslateMessage(&msg);
                _ = w32.DispatchMessageW(&msg);
            }
            std.Thread.sleep(5 * std.time.ns_per_ms);
        }
        try testing.expect(!toc_panel.sliding());
        try testing.expect(shownByStyle(toc_panel.hwnd));
        // T3040: the slide over, the card is its window again and the
        // compositor host (DirectComposition device, target, surface, the
        // device reference) is gone with the visual - a viewer at rest keeps
        // nothing of the slide's.
        try testing.expect(toc_panel.compHost() == null);
        // Each reversal was re-declared from where the card had got to, on
        // the compositor again, and none fell back to stepping. The "shut"
        // can land before the card has moved at all (same millisecond), and
        // then there is nothing to slide back: one or two declarations.
        if (on_comp) {
            try testing.expect(toc_panel.comp_slides > comp_slides_before);
            try testing.expect(toc_panel.comp_slides <= comp_slides_before + 2);
            try testing.expectEqual(@as(u32, 0), toc_panel.comp_failures);
        }
        log.warn("toc: slide path compositor={} declared={d} failures={d}", .{ on_comp, toc_panel.comp_slides, toc_panel.comp_failures });

        // Clicking a row scrolls the page to that heading and PINS it: the
        // page posts the pinned id back as an `active` message, which is what
        // moves the native selection — and using the overlay dismisses it.
        const target_id = try alloc.dupe(u8, pane.headings[1].id);
        defer alloc.free(target_id);
        pane.tocRowClicked(target_id);
        try testing.expect(!pane.toc_open);
        // The overlay leaves by SLIDING out (T543), so it is still on screen
        // for the length of the animation and hidden at the end of it. Waiting
        // it out is the assertion that a toggle lands in its final state.
        try testing.expect(toc_panel.sliding());
        if (on_comp) {
            try testing.expect(toc_panel.slidingOnCompositor());
            // Sliding out: the visual carries it, the window is already hidden.
            try testing.expect(!shownByStyle(toc_panel.hwnd));
        }
        var slide_timer = try std.time.Timer.start();
        while (slide_timer.read() < 5 * std.time.ns_per_s and toc_panel.sliding()) {
            while (w32.PeekMessageW(&msg, null, 0, 0, w32.PM_REMOVE) != 0) {
                _ = w32.TranslateMessage(&msg);
                _ = w32.DispatchMessageW(&msg);
            }
            std.Thread.sleep(5 * std.time.ns_per_ms);
        }
        try testing.expect(!toc_panel.sliding());
        try testing.expect(!shownByStyle(toc_panel.hwnd));
        try testing.expect(toc_panel.compHost() == null); // T3040, sliding out too
        var click_timer = try std.time.Timer.start();
        while (click_timer.read() < 30 * std.time.ns_per_s) {
            if (pane.active_heading) |a| {
                if (std.mem.eql(u8, a, target_id)) break;
            }
            while (w32.PeekMessageW(&msg, null, 0, 0, w32.PM_REMOVE) != 0) {
                _ = w32.TranslateMessage(&msg);
                _ = w32.DispatchMessageW(&msg);
            }
            std.Thread.sleep(10 * std.time.ns_per_ms);
        }
        log.warn("toc: click -> active={?s}", .{pane.active_heading});
        try testing.expect(pane.active_heading != null);
        try testing.expectEqualStrings(target_id, pane.active_heading.?);
        // The panel's highlighted row followed the page's report.
        try testing.expectEqual(@as(i32, 1), toc_panel.active);

        // Back to the original size for everything below.
        _ = w32.MoveWindow(pane.hwnd.?, 0, 0, 640, 480, 1);
        pane.syncBounds();
    }

    // CODE mode, on the same template: `setCode` clears the heading index, and
    // the page posts the empty list up the same bridge. Headings falling back
    // to zero is the page saying `window.__viewer.setCode` ran — a template
    // that reloaded and was never injected would leave the host's copy alone.
    const code_path = try std.fs.path.join(alloc, &.{ dir_path, "t90e.zig" });
    defer alloc.free(code_path);
    try pane.navigate(alloc, code_path);
    try testing.expectEqual(content.Mode.code, pane.mode);
    var code_timer = try std.time.Timer.start();
    while (code_timer.read() < 30 * std.time.ns_per_s and pane.headings.len != 0) {
        while (w32.PeekMessageW(&msg, null, 0, 0, w32.PM_REMOVE) != 0) {
            _ = w32.TranslateMessage(&msg);
            _ = w32.DispatchMessageW(&msg);
        }
        std.Thread.sleep(10 * std.time.ns_per_ms);
    }
    try testing.expectEqual(@as(usize, 0), pane.headings.len);
    try testing.expectEqualStrings("t90e.zig", pane.title.?);
    // T3047: a fresh template for a code file never loads the markdown parser
    // or the sanitizer, and `.zig` names no highlight.js language
    // (`content.highlightLanguage`), so this one loads nothing at all.
    {
        var probe: AssetsProbe = .{};
        try probe.run(alloc, web, &msg, null);
        log.warn("T3047 code pane assets: {s}", .{probe.text()});
        try testing.expectEqualStrings("\"\"", probe.text());
    }
    // No headings, no card: the TOC retracted with the document that fed it
    // (T160 — a code file gets no contents card, and neither does a
    // one-heading document, which the page reports as an empty list too).
    try testing.expectEqual(toc_layout.Mode.hidden, pane.toc_mode);
    try testing.expect(!shownByStyle(pane.toc.?.hwnd));
    // A code file in a language highlight.js knows loads highlight.js, and
    // still nothing else: the lazy load is synchronous, so the coloured
    // markup is on the page by the time `setCode` returns.
    {
        try tmp.dir.writeFile(.{ .sub_path = "t3047.js", .data = "const answer = 42;\n" });
        const js_path = try std.fs.path.join(alloc, &.{ dir_path, "t3047.js" });
        defer alloc.free(js_path);
        try pane.navigate(alloc, js_path);
        try testing.expectEqual(content.Mode.code, pane.mode);
        var probe: AssetsProbe = .{};
        try probe.run(alloc, web, &msg, "document.querySelector('code.language-javascript .hljs-keyword')");
        log.warn("T3047 javascript pane assets: {s}", .{probe.text()});
        try testing.expectEqualStrings("\"highlight\"", probe.text());
    }
    // ...and an IMAGE pane loads none of them: the picture is drawn by
    // image.js alone, which is the pane the audit measured paying ~280 KB of
    // script it never ran.
    {
        try tmp.dir.writeFile(.{
            .sub_path = "t3047.svg",
            .data = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"8\" height=\"8\"><rect width=\"8\" height=\"8\" fill=\"red\"/></svg>",
        });
        const svg_path = try std.fs.path.join(alloc, &.{ dir_path, "t3047.svg" });
        defer alloc.free(svg_path);
        try pane.navigate(alloc, svg_path);
        try testing.expectEqual(content.Mode.image, pane.mode);
        var probe: AssetsProbe = .{};
        // Wait for the picture itself, so the answer is read off a page that
        // has rendered its image rather than one still loading.
        try probe.run(alloc, web, &msg, "document.querySelector('#content img')");
        log.warn("T3047 image pane assets: {s}", .{probe.text()});
        try testing.expectEqualStrings("\"\"", probe.text());

        // What that saves, measured: the page's JS heap as it is, then with
        // every group forced in - which is what every image pane carried
        // before. Logged loud, and asserted only to be a real saving (the
        // vendored scripts alone are ~280 KB of source).
        const lazy_heap = try testHeapUsed(web, alloc);
        probe = .{};
        try probe.run(alloc, web, &msg, "ghozttyNeed('markdown') && ghozttyNeed('highlight') && ghozttyNeed('sanitize')");
        try testing.expectEqualStrings("\"highlight,markdown,sanitize\"", probe.text());
        const eager_heap = try testHeapUsed(web, alloc);
        log.warn("T3047 image pane JS heap: lazy={d} KB, every library loaded={d} KB, saved={d} KB", .{
            lazy_heap / 1024, eager_heap / 1024, (eager_heap -| lazy_heap) / 1024,
        });
        try testing.expect(eager_heap > lazy_heap + 256 * 1024);
    }

    // A missing file must not take the pane down: it renders the page's own
    // error card and the pane stays a live, navigable citizen.
    const missing = try std.fs.path.join(alloc, &.{ dir_path, "nope.md" });
    defer alloc.free(missing);
    try pane.navigate(alloc, missing);
    var miss_timer = try std.time.Timer.start();
    while (miss_timer.read() < 5 * std.time.ns_per_s) {
        while (w32.PeekMessageW(&msg, null, 0, 0, w32.PM_REMOVE) != 0) {
            _ = w32.TranslateMessage(&msg);
            _ = w32.DispatchMessageW(&msg);
        }
        std.Thread.sleep(10 * std.time.ns_per_ms);
    }
    try testing.expectEqual(State.ready, pane.state);

    // A second navigation moves `location` and leaves `home` where it was —
    // the pane's half of the Home button's contract.
    try pane.navigate(alloc, "about:blank");
    try testing.expectEqual(content.Mode.web, pane.mode);
    try testing.expectEqualStrings("about:blank", pane.location.?);
    try testing.expectEqualStrings(md_path, pane.home_location.?);
    // A location with no host is its own name — the blank browser pane's case.
    try testing.expectEqualStrings("about:blank", pane.title.?);

    // ------------------------------------------------------------------
    // T375: the bridge, on a real http:// page
    // ------------------------------------------------------------------
    //
    // Three undocumented slots and two design pins, all proven by one round
    // trip: `AddScriptToExecuteOnDocumentCreated` (slot 27) ran our blob in a
    // page we did not author, the shim (P1) turned a WebKit `postMessage` into
    // a WebView2 one, `add_WebMessageReceived` (slot 34) delivered it, and
    // `get_WebMessageAsJson` (args slot 4) handed back the JSON the parser
    // expects. A wrong index in any of them produces silence, not a wrong
    // answer, which is why the assertion is on CONTENT arriving.
    //
    // It has to be `http://`, not the local file above: the file already proved
    // navigation, and P2's whole point is that the toolbar reaches pages the
    // bundled template never touches. The server is a socket on loopback, so
    // this still holds on a box with no route out.
    var page: TestPage = undefined;
    try page.start();
    defer page.stop();
    const page_url = try std.fmt.allocPrint(alloc, "http://127.0.0.1:{d}/t375.html", .{page.port});
    defer alloc.free(page_url);

    try pane.navigate(alloc, page_url);
    // Before a byte of the page arrives the pane is already named — by its host,
    // which is what the address alone can say. This is the pre-load half of
    // T383, and it is asserted HERE because one line later the real title
    // overwrites it.
    try testing.expectEqualStrings("127.0.0.1", pane.title.?);
    var bridge_timer = try std.time.Timer.start();
    while (bridge_timer.read() < 30 * std.time.ns_per_s) {
        while (w32.PeekMessageW(&msg, null, 0, 0, w32.PM_REMOVE) != 0) {
            _ = w32.TranslateMessage(&msg);
            _ = w32.DispatchMessageW(&msg);
        }
        if (pane.active_heading != null and pane.headings.len > 0) break;
        std.Thread.sleep(10 * std.time.ns_per_ms);
    }
    log.warn("bridge: headings={d} active={?s}", .{ pane.headings.len, pane.active_heading });

    try testing.expectEqual(@as(usize, 2), pane.headings.len);
    try testing.expectEqualStrings("one", pane.headings[0].id);
    try testing.expectEqualStrings("One", pane.headings[0].text);
    try testing.expectEqual(@as(u8, 1), pane.headings[0].level);
    try testing.expectEqualStrings("two", pane.headings[1].id);
    try testing.expectEqual(@as(u8, 2), pane.headings[1].level);

    // The page reports whether `links.js` ran alongside the shim, which is
    // P2's claim: ONE blob, every part, on a real website. "blob-missing" here
    // would mean the shim was injected and the shared script was not — the
    // exact split the single-blob rule exists to make impossible. A
    // "+toolbar" suffix would mean the selection toolbar Mac 51905d81f
    // removed is still being injected (T3961).
    try testing.expectEqualStrings("blob-ran", pane.active_heading.?);

    // T383's live round trip: `add_DocumentTitleChanged` (46) delivered the
    // event and `get_DocumentTitle` (48) handed back the string, on a page we
    // did not author. The pane was called "127.0.0.1" a moment ago, so this is
    // the document renaming it — not the fallback still standing.
    try waitFor(&msg, 30, struct {
        fn named(p: *ViewerPane) bool {
            return p.title != null and std.mem.eql(u8, p.title.?, "t375");
        }
    }.named, &pane);
    log.warn("document title: {?s}", .{pane.title});
    try testing.expectEqualStrings("t375", pane.title.?);

    // ------------------------------------------------------------------
    // T390: `+reload`, both modes
    // ------------------------------------------------------------------
    //
    // Two vtable slots that were inside opaque runs until now — `Reload` (31)
    // and `CallDevToolsProtocolMethod` (36) — plus the branch that chooses
    // between them. A wrong index in either is silence or a corrupt call, and
    // nothing but a live runtime can tell.

    // WEB. The page reports which fetch it came from, so "req2" is the
    // document in front of the user having been re-fetched. The response is
    // cacheable and still fresh, so a cache-allowed reload would legitimately
    // have shown "req1" again — that is the failure this asserts against, and
    // `no_cache` is the same claim seen from the request side (Chromium sends
    // `no-cache` for a bypassing reload, `max-age=0` for an ordinary one).
    var reload_page: ReloadPage = undefined;
    try reload_page.start();
    defer reload_page.stop();
    const reload_url = try std.fmt.allocPrint(
        alloc,
        "http://127.0.0.1:{d}" ++ ReloadPage.path,
        .{reload_page.port},
    );
    defer alloc.free(reload_url);

    try pane.navigate(alloc, reload_url);
    try testing.expect(!pane.page_loaded);
    // Wait for BOTH the page's report and the completed-load flag: the
    // page's postMessage and NavigationCompleted are delivered in no
    // guaranteed order relative to each other, and under box load the
    // message wins the race often enough to fail a bare page_loaded assert
    // right after this wait (seen 2026-08-06 in the agent lane).
    try waitFor(&msg, 30, struct {
        fn ready(p: *ViewerPane) bool {
            return p.page_loaded and
                p.active_heading != null and std.mem.eql(u8, p.active_heading.?, "req1");
        }
    }.ready, &pane);
    try testing.expectEqualStrings("req1", pane.active_heading.?);
    // The completed load is what makes the next call a RELOAD rather than a
    // first load, and it is set for web mode too (nothing is injected there,
    // so the flag is the only thing that navigation-completed leaves behind).
    try testing.expect(pane.page_loaded);

    pane.reloadContent(.chrome);
    try waitFor(&msg, 30, struct {
        fn ready(p: *ViewerPane) bool {
            return p.active_heading != null and std.mem.eql(u8, p.active_heading.?, "req2");
        }
    }.ready, &pane);
    log.warn("reload: active={?s} requests={d} no_cache={}", .{
        pane.active_heading,
        reload_page.requests.load(.acquire),
        reload_page.no_cache.load(.acquire),
    });
    try testing.expectEqualStrings("req2", pane.active_heading.?);
    try testing.expectEqual(@as(u32, 2), reload_page.requests.load(.acquire));
    try testing.expect(reload_page.no_cache.load(.acquire));

    // FILE. The oracle is the FILE ON DISK changing under a pane that is
    // already showing it: a re-render that did not re-read would report the
    // two headings it already had. (`viewer.js` restores scroll across the
    // swap; that is the shared renderer's half and is not re-proven here.)
    try tmp.dir.writeFile(.{
        .sub_path = "t90e.md",
        .data = "# Alpha\n\n## Beta\n\n## Gamma\n",
    });
    try pane.navigate(alloc, md_path);
    try waitFor(&msg, 30, struct {
        fn ready(p: *ViewerPane) bool {
            return p.headings.len == 3;
        }
    }.ready, &pane);
    log.warn("reload: file grew to headings={d}", .{pane.headings.len});
    try testing.expectEqual(@as(usize, 3), pane.headings.len);

    // The reloaded file has TWO headings, not one: the page reports a table of
    // contents only from two headings up ("one heading is a title" —
    // `viewer.js:indexHeadings`), so a one-heading file would report zero and
    // be indistinguishable from a render that failed outright. The names change
    // as well as the count, which is what separates "re-read the file" from
    // "re-showed the two headings it already had".
    try tmp.dir.writeFile(.{ .sub_path = "t90e.md", .data = "# Delta\n\n## Epsilon\n" });
    pane.reloadContent(.chrome);
    try waitFor(&msg, 30, struct {
        fn ready(p: *ViewerPane) bool {
            return p.headings.len == 2 and std.mem.eql(u8, p.headings[0].text, "Delta");
        }
    }.ready, &pane);
    log.warn("reload: file re-rendered to headings={d} first={?s}", .{
        pane.headings.len,
        if (pane.headings.len > 0) pane.headings[0].text else null,
    });
    try testing.expectEqual(@as(usize, 2), pane.headings.len);
    try testing.expectEqualStrings("Delta", pane.headings[0].text);
    try testing.expectEqualStrings("Epsilon", pane.headings[1].text);

    // ------------------------------------------------------------------
    // T391: live reload — the same re-render, with NOBODY asking for it
    // ------------------------------------------------------------------
    //
    // Everything above called `reloadContent`. From here the test only touches
    // the FILE, so what is under test is the whole chain the user has: watcher
    // thread → `WM_APP_VIEWER_RELOAD` → debounce → render. The pane is at
    // `md_path`, so the watcher `navigate` armed is the one that must fire.
    try testing.expect(pane.watcher.isRunning());

    // An ordinary in-place save. Three headings, none of them the two on
    // screen, so a render that did not re-read the file is not mistakable for a
    // render that did.
    try tmp.dir.writeFile(.{
        .sub_path = "t90e.md",
        .data = "# Zeta\n\n## Eta\n\n## Theta\n",
    });
    try waitFor(&msg, 30, struct {
        fn ready(p: *ViewerPane) bool {
            return p.headings.len == 3 and std.mem.eql(u8, p.headings[0].text, "Zeta");
        }
    }.ready, &pane);
    log.warn("watch: in-place save -> headings={d} first={?s}", .{
        pane.headings.len,
        if (pane.headings.len > 0) pane.headings[0].text else null,
    });
    try testing.expectEqual(@as(usize, 3), pane.headings.len);
    try testing.expectEqualStrings("Zeta", pane.headings[0].text);

    // The ATOMIC save — write a scratch file, rename it over the target — which
    // is what every real editor does and the case that orphans a watch bound to
    // a file handle. On Windows the notification is for the NAME, so this must
    // work with no re-arm anywhere; if it ever needs one, this is what says so.
    try tmp.dir.writeFile(.{
        .sub_path = "t90e.md.tmp",
        .data = "# Iota\n\n## Kappa\n",
    });
    try tmp.dir.rename("t90e.md.tmp", "t90e.md");
    try waitFor(&msg, 30, struct {
        fn ready(p: *ViewerPane) bool {
            return p.headings.len == 2 and std.mem.eql(u8, p.headings[0].text, "Iota");
        }
    }.ready, &pane);
    log.warn("watch: atomic save -> headings={d} first={?s}", .{
        pane.headings.len,
        if (pane.headings.len > 0) pane.headings[0].text else null,
    });
    try testing.expectEqual(@as(usize, 2), pane.headings.len);
    try testing.expectEqualStrings("Iota", pane.headings[0].text);
    try testing.expectEqualStrings("Kappa", pane.headings[1].text);

    // A website has no file to watch, and leaving the previous file's watch
    // running would re-render a document the pane is no longer showing.
    try pane.navigate(alloc, reload_url);
    try testing.expect(!pane.watcher.isRunning());
    // ...and coming back re-arms it, which is the only re-arm this platform
    // needs.
    try pane.navigate(alloc, md_path);
    try testing.expect(pane.watcher.isRunning());

    // ------------------------------------------------------------------
    // T400: leaving a document CANCELS a debounce it already armed
    // ------------------------------------------------------------------
    //
    // A save landing inside the ~100ms debounce window of the user navigating
    // away used to leave a one-shot timer running on the host window, and
    // firing it re-rendered wherever the pane HAD GONE — for a web
    // destination `refetchFromOrigin`, an unrequested cache-bypassing
    // re-fetch of a page the user just opened. Modelled exactly: arm the
    // timer with the very message the watcher thread posts, then navigate
    // WITHOUT pumping in between, which is the whole window the bug lives in.
    const t400_host = pane.hwnd.?;

    // Positive control: the watcher's message really does arm a timer on this
    // window (`KillTimer` answers nonzero only when there was one to kill), so
    // "nothing armed" below is a cancellation and not an arming that quietly
    // stopped working.
    _ = w32.SendMessageW(t400_host, WM_APP_VIEWER_RELOAD, 0, 0);
    try testing.expect(w32.KillTimer(t400_host, reload_timer_id) != 0);

    // THE ORACLE, and it is the timer itself rather than the fetch it would
    // have caused: armed, navigated away, and nothing left on the host window
    // the instant `navigate` returns — before a single message has been
    // pumped, which is the whole window the bug lives in. Restoring the bug
    // (drop the `KillTimer` from `syncWatcher`) turns this line red.
    //
    // Counting fetches cannot do this job, and the reason is worth recording:
    // a stale timer that fires while the destination is STILL LOADING hits
    // `reloadPlan`'s `full_load` branch, not `refetch` — it re-navigates to a
    // page the cache already holds, so the server sees nothing. Loading needs
    // pumping and pumping is what fires the timer, so that is the ordering the
    // race actually lands in (measured: the mutation is invisible at the
    // server in both cache states). The redundant render is real either way;
    // only the timer says so reliably.
    const before_nav = reload_page.requests.load(.acquire);
    _ = w32.SendMessageW(t400_host, WM_APP_VIEWER_RELOAD, 0, 0);
    try pane.navigate(alloc, reload_url);
    try testing.expectEqual(@as(i32, 0), w32.KillTimer(t400_host, reload_timer_id));

    // The end-to-end companion: with the debounce cancelled, nothing fetches
    // AFTER the destination settles, however long we pump past the window.
    // Weaker than the line above (see why, there), but it is the user-visible
    // claim — the page they opened is not re-loaded behind their back.
    //
    // Only the post-settle delta is asserted. The navigation's own cost is
    // Chromium's cache's business (the response is `max-age=600`): 0 or 1
    // depending on cache warmth, and equating it against a separately measured
    // expectation is what made this arm flake about one run in three (T690
    // calibrated it away, T596 finished the job — two cache-dependent
    // measurements never HAVE to agree). Nothing navigates between the two
    // reads below, so the asserted number cannot depend on cache state at
    // all. The navigation's cost is logged, not asserted.
    try waitFor(&msg, 30, struct {
        fn ready(p: *ViewerPane) bool {
            return p.mode == .web and p.page_loaded;
        }
    }.ready, &pane);
    const t400_settled = reload_page.requests.load(.acquire);
    pumpFor(&msg, reload_debounce_ms * 4);
    const after_settle = reload_page.requests.load(.acquire) - t400_settled;
    log.warn("t400: navigation cost {d} fetch(es); pumping past the debounce window cost {d}, expected 0", .{
        t400_settled - before_nav,
        after_settle,
    });
    try testing.expectEqual(@as(u32, 0), after_settle);

    // Leave the pane where the T391 section left it: on the file, watching.
    try pane.navigate(alloc, md_path);
    try testing.expect(pane.watcher.isRunning());

    // ------------------------------------------------------------------
    // T593: the DOCUMENT leaving, rather than the address bar
    // ------------------------------------------------------------------
    //
    // Everything above leaves a document through `pane.navigate`. The other
    // way out is the document moving on its own: a rendered `.html` file whose
    // script sends the pane to a website. That reaches the SAME `syncCommitted`
    // web branch, but through `SourceChanged` instead of through `navigate` —
    // and until T593 nothing asserted the shared invariant on this caller, so
    // putting a bare `watcher.stop()` back here alone would leave every test
    // green.
    //
    // Why a live page and not the markdown pane: in file mode every
    // new-document http navigation IS a link (`classifyLink` → `.browser`), so
    // it is cancelled and handed to the browser and never commits here. A live
    // page owns its own navigation, and a move the PAGE makes — as opposed to a
    // click — stays in the pane. Driving it with `executeScript` would measure
    // the wrong thing for the same reason the popup gate records two slots:
    // `ExecuteScript` carries a transient user gesture, which is precisely the
    // "the user clicked" signal `routesAsLivePageLink` routes out. The page has
    // to move itself.
    const t593_html = try std.fs.path.join(alloc, &.{ dir_path, "t593.html" });
    defer alloc.free(t593_html);
    {
        const body = try std.fmt.allocPrint(alloc,
            \\<!doctype html><title>T593</title><h1>Leaving</h1>
            \\<script>setTimeout(function () {{ location.href = "{s}"; }}, 400);</script>
        , .{reload_url});
        defer alloc.free(body);
        try tmp.dir.writeFile(.{ .sub_path = "t593.html", .data = body });
    }
    try pane.navigate(alloc, t593_html);
    try testing.expectEqual(content.Mode.html, pane.mode);
    try testing.expect(pane.watcher.isRunning());

    // Positive control on this pane, as in T400: the watcher's message really
    // does arm a timer on the host window, so the zero asserted below is a
    // cancellation rather than an arming that quietly stopped working.
    _ = w32.SendMessageW(t400_host, WM_APP_VIEWER_RELOAD, 0, 0);
    try testing.expect(w32.KillTimer(t400_host, reload_timer_id) != 0);

    // The page has to be pumped to load and then to move itself — and pumping
    // is the one thing that would fire a debounce, which is why T400 could
    // assert without pumping at all and this cannot. So the timer is RE-ARMED
    // every slice (`SetTimer` on a live id restarts it, the same collapse a
    // burst of saves gets) and the loop leaves within one slice of the commit.
    // The 100ms debounce therefore never has 100ms to itself: a timer that is
    // gone below was killed by the code under test and by nothing else.
    var t593_flipped = false;
    {
        var t593_timer = try std.time.Timer.start();
        while (t593_timer.read() < 30 * std.time.ns_per_s) {
            _ = w32.SendMessageW(t400_host, WM_APP_VIEWER_RELOAD, 0, 0);
            pumpFor(&msg, 20);
            if (pane.mode == .web) {
                t593_flipped = true;
                break;
            }
        }
    }
    log.warn("t593: page moved itself={} mode={s} watching={} at={?s}", .{
        t593_flipped,
        @tagName(pane.mode),
        pane.watcher.isRunning(),
        pane.location,
    });
    try testing.expect(t593_flipped);
    try testing.expect(std.mem.startsWith(u8, pane.location.?, "http://127.0.0.1"));

    // The two halves of the invariant, now on the in-page caller: the watch on
    // the html file is stopped, and the debounce armed a moment ago is gone.
    // Reverting that branch to a bare `watcher.stop()` turns the second red.
    try testing.expect(!pane.watcher.isRunning());
    try testing.expectEqual(@as(i32, 0), w32.KillTimer(t400_host, reload_timer_id));

    // Back onto the markdown file the sections below expect, watching.
    try pane.navigate(alloc, md_path);
    try testing.expect(pane.watcher.isRunning());

    // ------------------------------------------------------------------
    // T159: history — the slots, the handler IIDs, and the file<->web
    // boundary
    // ------------------------------------------------------------------
    //
    // Recorded handlers are the runtime accepting subscriptions at slots 11
    // (`add_SourceChanged`) and 13 (`add_HistoryChanged`) — and the events
    // FIRING below is the proof of the two handler IIDs, which no header on
    // this box can vouch for: the runtime QIs our callback for exactly that
    // GUID before ever invoking it, so a wrong one is an event that never
    // arrives, and every wait below times out.
    try testing.expect(pane.source_handler != null);
    try testing.expect(pane.history_handler != null);

    // Let the file FINISH rendering so the boundary test below has a real
    // "before". `page_loaded` is the load-completed bit, and it is the guard
    // that matters: the stale headings from the watch section would satisfy
    // a headings-only wait instantly, and the next navigation would then
    // abort this one mid-load — a race, not a test.
    try waitFor(&msg, 30, struct {
        fn ready(p: *ViewerPane) bool {
            return p.page_loaded and p.headings.len == 2 and
                std.mem.eql(u8, p.headings[0].text, "Iota");
        }
    }.ready, &pane);

    // Onto the web. `get_CanGoBack` (38) must flip true — the template entry
    // is behind us — and `HistoryChanged` firing at all is what delivers it.
    try pane.navigate(alloc, reload_url);
    // `page_loaded` too: issuing GoBack while the forward load is still in
    // flight cancels that load instead of testing the boundary.
    //
    // And the web view must have COMMITTED the website (T1735). `navigate`
    // sets `mode` and `location` itself, before the browser has moved, and
    // `can_go_back` was already true from the entries behind the template; so
    // a late NavigationCompleted from the template's own load satisfied all
    // three flags while the template was still the current entry. Under full
    // CPU load that happened 1 run in 3: GoBack then walked from the TEMPLATE
    // onto the website the T593 section left behind it, cancelling the
    // forward load, and the pane sat on that older t390 entry for the whole
    // 30s. The committed Source is the one thing `navigate` cannot fake.
    try waitFor(&msg, 30, struct {
        fn ready(p: *ViewerPane) bool {
            if (!(p.mode == .web and p.can_go_back and p.page_loaded)) return false;
            const committed = testCommittedSource(p) orelse return false;
            defer testing.allocator.free(committed);
            if (viewMode(committed) == .web) return true;
            if (!t1735_stale_logged) {
                t1735_stale_logged = true;
                log.warn("t1735: flags said loaded while the web view still showed {s}", .{committed});
            }
            return false;
        }
    }.ready, &pane);
    log.warn("history: web, can_back={} can_fwd={}", .{ pane.can_go_back, pane.can_go_forward });
    try testing.expect(pane.can_go_back);

    // `GoBack` (40): the browser walks onto the template again, and the pane
    // must go back to RENDERING THE FILE — docs/claude/viewers.md's "going Back from a
    // website re-renders the file". SourceChanged flips the mode, the
    // NavigationCompleted that follows re-injects the content, and the
    // headings coming back is the whole chain having run.
    pane.goBack();
    try waitFor(&msg, 30, struct {
        fn ready(p: *ViewerPane) bool {
            return p.mode == .markdown and p.headings.len == 2 and
                std.mem.eql(u8, p.headings[0].text, "Iota");
        }
    }.ready, &pane);
    log.warn("history: back -> mode={s} headings={d}", .{ @tagName(pane.mode), pane.headings.len });
    try testing.expectEqual(content.Mode.markdown, pane.mode);
    try testing.expectEqualStrings(md_path, pane.location.?);
    try testing.expect(pane.watcher.isRunning());

    // `GoForward` (41): the web page is ahead of us again.
    try waitFor(&msg, 30, struct {
        fn ready(p: *ViewerPane) bool {
            return p.can_go_forward;
        }
    }.ready, &pane);
    pane.goForward();
    try waitFor(&msg, 30, struct {
        fn ready(p: *ViewerPane) bool {
            return p.mode == .web;
        }
    }.ready, &pane);
    try testing.expect(std.mem.startsWith(u8, pane.location.?, "http://127.0.0.1"));
    // Leaving the file cleared its TOC and its watch (the web page will
    // never post headings to clear them itself).
    try testing.expect(!pane.watcher.isRunning());

    // Home: back to the location the pane was OPENED with (the markdown
    // file, from the very first navigate in this test).
    try testing.expectEqualStrings(md_path, pane.home_location.?);
    pane.goHome();
    try waitFor(&msg, 30, struct {
        fn ready(p: *ViewerPane) bool {
            return p.page_loaded and p.mode == .markdown and p.headings.len == 2;
        }
    }.ready, &pane);
    try testing.expectEqualStrings(md_path, pane.location.?);

    // ------------------------------------------------------------------
    // T159: the chrome itself — the bar exists, reserves its band, and the
    // address field holds the retypable location selected
    // ------------------------------------------------------------------
    try testing.expect(pane.nav != null);
    const nav = pane.nav.?;

    try testing.expect(pane.focusAddressBar());
    try testing.expectEqual(@as(?w32.HWND, nav.edit), w32.GetFocus());

    // The content edge moved down by exactly the bar's height — the bar
    // reserves space, never covers the page.
    {
        var cr: w32.RECT = undefined;
        try testing.expect(w32.GetClientRect(pane.hwnd.?, &cr) != 0);
        const nl = nav_layout.Layout.init(pane.scale, cr.right - cr.left, nav.shown());
        const nb = c.bounds().?;
        try testing.expectEqual(nl.bar_h, nb.top);
    }

    // The field shows the file's own path (the Mac-style display text) with
    // the whole address selected, ready to replace.
    {
        var abuf: [4096]u8 = undefined;
        try testing.expectEqualStrings(md_path, nav.addressText(&abuf));
        const sel = w32.SendMessageW(nav.edit, w32.EM_GETSEL, 0, 0);
        const sel_start: u16 = @intCast(@as(usize, @bitCast(sel)) & 0xFFFF);
        const sel_end: u16 = @intCast((@as(usize, @bitCast(sel)) >> 16) & 0xFFFF);
        try testing.expectEqual(@as(u16, 0), sel_start);
        try testing.expect(sel_end > 0); // whole address, not a bare caret
    }

    // Submitting an address navigates through the SAME omnibox completion
    // the unit tests pin: a bare host:port completes to http:// and the pane
    // goes web. This is the Enter path minus the keystroke (the main loop's
    // routing is one line; the behavior is here).
    {
        var url_buf: [64]u8 = undefined;
        const bare = try std.fmt.bufPrint(&url_buf, "127.0.0.1:{d}{s}", .{
            reload_page.port,
            ReloadPage.path,
        });
        pane.navigateFromAddress(bare);
        try waitFor(&msg, 30, struct {
            fn ready(p: *ViewerPane) bool {
                return p.mode == .web;
            }
        }.ready, &pane);
        try testing.expect(std.mem.startsWith(u8, pane.location.?, "http://127.0.0.1"));
    }

    // ------------------------------------------------------------------
    // T392: link routing — NavigationStarting cancels and routes
    // ------------------------------------------------------------------
    //
    // The recorded handler is the runtime accepting a subscription at slot 7
    // (`add_NavigationStarting`; one slot off is `NavigateToString` or a
    // token-taking remove). The routing below FIRING is the proof of the
    // handler's IID and of the args layout — the URI read and the cancel
    // written are both args slots, and a wrong one is silence or a corrupt
    // call. Note every section above already ran with this handler live, so
    // the history walks and reloads that passed are the allow half of the
    // policy: a gate that routed too much would have broken them.
    try testing.expect(pane.navigation_starting_handler != null);

    // Routed links land in the sink instead of the OS — a green lane must
    // not open the user's real browser — and a bare test pane has no split
    // tree to open a viewer into anyway.
    var sink: LinkSink = .{ .alloc = alloc };
    defer sink.deinit();
    link_sink = &sink;
    defer link_sink = null;

    // One document, one link per routed class. The linked markdown file
    // EXISTS (relative links are existence-checked); nope-linked.md does not.
    try tmp.dir.writeFile(.{ .sub_path = "linked.md", .data = "# Linked\n" });
    try tmp.dir.writeFile(.{
        .sub_path = "links.md",
        .data = "[missing](nope-linked.md)\n\n[doc](linked.md)\n\n" ++
            "[code](t90e.zig)\n\n[ext](https://example.com/x)\n\n" ++
            "[jump](ghoztty://focus/dev)\n",
    });
    const links_path = try std.fs.path.join(alloc, &.{ dir_path, "links.md" });
    defer alloc.free(links_path);
    try pane.navigate(alloc, links_path);
    try waitFor(&msg, 30, struct {
        fn ready(p: *ViewerPane) bool {
            return p.page_loaded and p.mode == .markdown and p.documentRendered();
        }
    }.ready, &pane);

    // Synthesized clicks, which is why the gate keys on the navigation KIND
    // rather than `IsUserInitiated` (a script click reports false there; a
    // real one reports true; both are NEW_DOCUMENT). Each click is issued
    // after the previous one's entry arrived, and the ExecuteScript queue
    // orders the first against the `setMarkdown` that renders the links.
    //
    // The MISSING link goes first and must produce nothing — proven by
    // position: if it opened anything, ITS entry would sit where the split's
    // is asserted below.
    pane.executeScript(alloc, "document.querySelector('a[href=\"nope-linked.md\"]').click()");
    pane.executeScript(alloc, "document.querySelector('a[href=\"linked.md\"]').click()");
    try waitFor(&msg, 30, struct {
        fn ready(p: *ViewerPane) bool {
            _ = p;
            return link_sink.?.entries.items.len >= 1;
        }
    }.ready, &pane);
    pane.executeScript(alloc, "document.querySelector('a[href=\"t90e.zig\"]').click()");
    try waitFor(&msg, 30, struct {
        fn ready(p: *ViewerPane) bool {
            _ = p;
            return link_sink.?.entries.items.len >= 2;
        }
    }.ready, &pane);
    pane.executeScript(alloc, "document.querySelector('a[href=\"https://example.com/x\"]').click()");
    try waitFor(&msg, 30, struct {
        fn ready(p: *ViewerPane) bool {
            _ = p;
            return link_sink.?.entries.items.len >= 3;
        }
    }.ready, &pane);

    // T695: a `ghoztty://` link is answered IN PROCESS and never navigates.
    // Clicking it at all is also the sanitizer's test: DOMPurify's default URI
    // allowlist does not carry the scheme, so before `viewer.js` widened it the
    // anchor rendered with NO href — `querySelector('a[href=…]')` would find
    // nothing and no entry would ever arrive here.
    pane.executeScript(alloc, "document.querySelector('a[href=\"ghoztty://focus/dev\"]').click()");
    try waitFor(&msg, 30, struct {
        fn ready(p: *ViewerPane) bool {
            _ = p;
            return link_sink.?.entries.items.len >= 4;
        }
    }.ready, &pane);

    log.warn("link routing: {d} routed", .{sink.entries.items.len});
    try testing.expectEqual(@as(usize, 4), sink.entries.items.len);
    {
        const linked_path = try std.fs.path.join(alloc, &.{ dir_path, "linked.md" });
        defer alloc.free(linked_path);
        // A markdown link opens a viewer split at the RESOLVED path, next to
        // the viewed file.
        const want_split = try std.fmt.allocPrint(alloc, "split:{s}", .{linked_path});
        defer alloc.free(want_split);
        try testing.expectEqualStrings(want_split, sink.entries.items[0]);
        // A code file goes to its default app.
        const want_app = try std.fmt.allocPrint(alloc, "app:{s}", .{code_path});
        defer alloc.free(want_app);
        try testing.expectEqualStrings(want_app, sink.entries.items[1]);
        // An external URL goes to the default browser, byte-for-byte.
        try testing.expectEqualStrings("browser:https://example.com/x", sink.entries.items[2]);
        // A `ghoztty://` link stays here — not the browser, not a split, not
        // the shell — and carries the whole URL to the in-process handler.
        try testing.expectEqualStrings("focus:ghoztty://focus/dev", sink.entries.items[3]);
    }

    // Every routed click was CANCELLED: the pane never left the template, and
    // it still believes — correctly — that it is showing the links file.
    {
        const raw = web.sourceRaw().?;
        defer w32.CoTaskMemFree(@ptrCast(raw));
        const src = try std.unicode.utf16LeToUtf8Alloc(alloc, std.mem.span(raw));
        defer alloc.free(src);
        try testing.expectEqualStrings(content.page_url, src);
    }
    try testing.expectEqual(content.Mode.markdown, pane.mode);
    try testing.expectEqualStrings(links_path, pane.location.?);

    // ------------------------------------------------------------------
    // T825: a cross-site click in a LIVE page leaves for the browser
    // ------------------------------------------------------------------
    //
    // The section above is the FILE policy, where the pane owns the document.
    // This one is the live-page policy, where it does not: a rendered `.html`
    // mock clicks through its own pages in place, and a click OUT of them goes
    // to the browser, because this web view's cookie store is nobody else's and
    // the page would render logged-out here.
    //
    // Three claims, and each one is the other two's control:
    //
    //  - a page that navigates ITSELF off-site keeps the pane, so a page's own
    //    machinery is untouched — this is the case `IsUserInitiated` decides,
    //    and the one that proves the gate is read at all;
    //  - a CLICK off-site is cancelled and routed — which also proves `Source`
    //    still names the page being LEFT when `NavigationStarting` fires, since
    //    a `Source` already moved on would compare the target against itself
    //    and allow everything;
    //  - a same-site click is untouched, so a multi-page local mock still
    //    works — the regression this feature could most easily cause.
    //
    // The fourth claim is everything ABOVE this block: every navigation in this
    // test so far was the PANE's own, several of them off-site (the template to
    // a loopback server and back), and all of them still landed. That is the
    // `self_nav_pending` half of the gate, and without it this feature cancels
    // `--view=<url>` itself — WebView2's `IsUserInitiated` is TRUE for a host
    // `Navigate`, measured here the hard way (the first version of this section
    // cancelled T375's own page load).
    //
    // What stands in for a press is an `ExecuteScript` click, and it is a fair
    // stand-in for the reason it is NOT a fair stand-in for a page's own
    // script: `ExecuteScript` runs with user activation, so its click reaches
    // `NavigationStarting` with the same `IsUserInitiated` a real press does
    // (measured — an earlier draft used it as the negative control and it
    // routed). The genuinely page-driven case therefore has to come from the
    // page itself, which is what `t825-auto.html` below is.
    {
        // Two more UTF-16 string literals in a test function that already has
        // many; the default quota is spent long before this block.
        @setEvalBranchQuota(20_000);
        try testing.expectEqual(@as(usize, 4), sink.entries.items.len);

        // No modifiers, stated rather than sampled: the routed click below
        // reads the keyboard (T926), and a Ctrl held at this desk must not turn
        // the browser hand-off into a split — the T860 flake, on this path.
        mods_probe = &struct {
            fn f() LinkMods {
                return .{};
            }
        }.f;
        defer mods_probe = null;

        // Both off-site targets point at the loopback server: a different site
        // from the page host, and unlike a real external URL it is reachable,
        // so the page-driven control can actually complete its navigation.
        //
        // It reports itself through the bridge, and that report — not
        // `page_loaded` — is what the waits below key on: `page_loaded` is left
        // standing from the PREVIOUS document while a navigation is in flight,
        // so a wait on it can return with the old page still in the view, and
        // the click then lands on a document that has no such link (measured:
        // it cost a green-looking run that routed nothing).
        const mock = try std.fmt.allocPrint(alloc,
            \\<!doctype html><meta charset="utf-8"><title>t825</title>
            \\<a id="ext" href="{s}">out</a>
            \\<a id="same" href="t825-two.html">in</a>
            \\<script>
            \\(function () {{
            \\  var w = window.webkit && window.webkit.messageHandlers
            \\    && window.webkit.messageHandlers.viewerTOC;
            \\  if (!w) return;
            \\  w.postMessage({{ type: "active", id: "t825-one" }});
            \\}})();
            \\</script>
            \\
        , .{page_url});
        defer alloc.free(mock);
        try tmp.dir.writeFile(.{ .sub_path = "t825-one.html", .data = mock });
        try tmp.dir.writeFile(.{
            .sub_path = "t825-two.html",
            .data = "<!doctype html><meta charset=\"utf-8\"><title>t825-two</title><p>two\n",
        });
        // The page's OWN navigation: script at load time, no gesture behind it
        // anywhere — the one thing `ExecuteScript` cannot stand in for, since
        // that carries user activation of its own.
        const auto = try std.fmt.allocPrint(alloc,
            \\<!doctype html><meta charset="utf-8"><title>t825-auto</title>
            \\<script>location.href = "{s}";</script>
            \\
        , .{page_url});
        defer alloc.free(auto);
        try tmp.dir.writeFile(.{ .sub_path = "t825-auto.html", .data = auto });
        const one_path = try std.fs.path.join(alloc, &.{ dir_path, "t825-one.html" });
        defer alloc.free(one_path);
        const auto_path = try std.fs.path.join(alloc, &.{ dir_path, "t825-auto.html" });
        defer alloc.free(auto_path);

        const load_mock = struct {
            fn ready(p: *ViewerPane) bool {
                const a = p.active_heading orelse return false;
                return p.mode == .html and std.mem.eql(u8, a, "t825-one");
            }
        }.ready;

        // (1) A page navigating itself off-site is the page's business: the
        // pane follows it to the server and nothing is routed. A gate that
        // ignored `IsUserInitiated` would cancel this and the pane would sit
        // on the mock forever, which is the timeout below.
        try pane.navigate(alloc, auto_path);
        try waitFor(&msg, 30, struct {
            fn ready(p: *ViewerPane) bool {
                return p.mode == .web;
            }
        }.ready, &pane);
        try testing.expectEqual(@as(usize, 4), sink.entries.items.len);

        // (2) The same destination, reached by a CLICK.
        try pane.navigate(alloc, one_path);
        try waitFor(&msg, 30, load_mock, &pane);
        log.warn("t825: mock loaded mode={s} report={?s} self_nav={d}", .{
            @tagName(pane.mode),
            pane.active_heading,
            pane.self_nav_pending,
        });
        pane.executeScript(alloc, "document.getElementById('ext').click()");
        try waitFor(&msg, 30, struct {
            fn ready(p: *ViewerPane) bool {
                _ = p;
                return link_sink.?.entries.items.len >= 5;
            }
        }.ready, &pane);

        const want_ext = try std.fmt.allocPrint(alloc, "browser:{s}", .{page_url});
        defer alloc.free(want_ext);
        log.warn("t825: after click routed={d} mode={s}", .{
            sink.entries.items.len,
            @tagName(pane.mode),
        });
        try testing.expectEqualStrings(want_ext, sink.entries.items[4]);

        // Cancelled, not merely reported: the pane is still the mock.
        try testing.expectEqual(content.Mode.html, pane.mode);
        {
            const raw2 = web.sourceRaw().?;
            defer w32.CoTaskMemFree(@ptrCast(raw2));
            const src = try std.unicode.utf16LeToUtf8Alloc(alloc, std.mem.span(raw2));
            defer alloc.free(src);
            try testing.expect(std.mem.startsWith(
                u8,
                src,
                "https://" ++ content.page_virtual_host ++ "/",
            ));
        }

        // ------------------------------------------------------------------
        // T926: the link out takes the banner's modifier scheme
        // ------------------------------------------------------------------
        //
        // Mac sends the same click through `BannerLinkOpener`: Cmd to a side
        // pane, Cmd-Shift to a window. WebView2 carries no modifiers, so the
        // pane reads them off the keyboard — stubbed here, since what Ctrl
        // DOES is the claim and a desk's keyboard is not.
        //
        // Two routes, because Chromium has two: a click reaches
        // `NavigationStarting` (legs 4 and 5), but a Ctrl-click on a link is a
        // new-tab request and reaches `NewWindowRequested` instead (leg 6,
        // driven by `window.open` from the gesture `ExecuteScript` carries).
        // Its same-site control is T163's own Ctrl leg, which adopts.
        const Leg = struct {
            fn none() LinkMods {
                return .{};
            }
            fn ctrl() LinkMods {
                return .{ .ctrl = true };
            }
            fn ctrlShift() LinkMods {
                return .{ .ctrl = true, .shift = true };
            }
            fn routed(n: usize) type {
                return struct {
                    fn ready(p: *ViewerPane) bool {
                        _ = p;
                        return link_sink.?.entries.items.len >= n;
                    }
                };
            }
        };

        // Each leg clicks the link at a URL of its own (T1734). Chromium drops a
        // click on a link whose previous navigation to that SAME URL was
        // cancelled a moment ago: the script runs, the click lands, and no
        // `NavigationStarting` is ever raised. On an idle box that window closes
        // before the next leg; under load it does not, and the leg waited out
        // its 30s with routed=5 (measured 3 of 3 with every core busy, green
        // with a 3s pause in front of each click). A distinct query per leg
        // takes the duplicate out of the question without a sleep, and the
        // route is still the same off-site click.
        const Click = struct {
            fn at(a: Allocator, p: *ViewerPane, url: []const u8) !void {
                const js = try std.fmt.allocPrint(
                    a,
                    "(function(){{var e=document.getElementById('ext');e.href='{s}';e.click();}})()",
                    .{url},
                );
                defer a.free(js);
                p.executeScript(a, js);
            }
        };

        // (4) Ctrl: a side pane, and the page stays put.
        mods_probe = &Leg.ctrl;
        const leg4_url = try std.fmt.allocPrint(alloc, "{s}?leg=4", .{page_url});
        defer alloc.free(leg4_url);
        try Click.at(alloc, &pane, leg4_url);
        try waitFor(&msg, 30, Leg.routed(6).ready, &pane);
        const want_leg4 = try std.fmt.allocPrint(alloc, "split:{s}", .{leg4_url});
        defer alloc.free(want_leg4);
        try testing.expectEqualStrings(want_leg4, sink.entries.items[5]);
        try testing.expectEqual(content.Mode.html, pane.mode);

        // (5) Ctrl+Shift: a window of its own.
        mods_probe = &Leg.ctrlShift;
        const leg5_url = try std.fmt.allocPrint(alloc, "{s}?leg=5", .{page_url});
        defer alloc.free(leg5_url);
        try Click.at(alloc, &pane, leg5_url);
        try waitFor(&msg, 30, Leg.routed(7).ready, &pane);
        const want_window = try std.fmt.allocPrint(alloc, "window:{s}", .{leg5_url});
        defer alloc.free(want_window);
        try testing.expectEqualStrings(want_window, sink.entries.items[6]);

        const want_split = try std.fmt.allocPrint(alloc, "split:{s}", .{page_url});
        defer alloc.free(want_split);

        // (6) The popup route: Ctrl on a user's request for an off-site window
        // is the same click, and goes to a side pane rather than being adopted.
        mods_probe = &Leg.ctrl;
        {
            const js = try std.fmt.allocPrint(alloc, "window.open('{s}')", .{page_url});
            defer alloc.free(js);
            pane.executeScript(alloc, js);
        }
        try waitFor(&msg, 30, Leg.routed(8).ready, &pane);
        try testing.expectEqualStrings(want_split, sink.entries.items[7]);
        log.warn("t926: routed={d} mode={s}", .{ sink.entries.items.len, @tagName(pane.mode) });
        try testing.expectEqual(content.Mode.html, pane.mode);
        mods_probe = &Leg.none;

        // (3) A click that stays on the site is untouched — same gesture, same
        // gate, and the pane walks to the mock's second page in place.
        pane.executeScript(alloc, "document.getElementById('same').click()");
        try waitFor(&msg, 30, struct {
            fn ready(p: *ViewerPane) bool {
                const fp = p.file_path orelse return false;
                return std.mem.endsWith(u8, fp, "t825-two.html");
            }
        }.ready, &pane);
        log.warn("t825: same-site click walked to {?s}, routed={d}", .{
            pane.file_path,
            sink.entries.items.len,
        });
        try testing.expectEqual(@as(usize, 8), sink.entries.items.len);
        try testing.expectEqual(content.Mode.html, pane.mode);

    }

    // ------------------------------------------------------------------
    // T826: a right-click on a link offers Ghoztty's menu, on any page
    // ------------------------------------------------------------------
    //
    // The whole chain, end to end: the shared `links.js` decides the click
    // landed on a link it has actions for, suppresses the page's own menu and
    // posts the href; the shim carries it; `parse` reads it; and the pane
    // resolves it to what the menu will ACT on. Only the last hop — tracking a
    // modal popup — is stubbed by the sink, because nothing on a test desktop
    // would ever dismiss it.
    //
    // Three claims, each the others' control:
    //
    //  - a link the menu has actions for is recognised on a page we did not
    //    author, which is the half a `<script src>` in the template could never
    //    reach (and the reason this rides the injected blob at all);
    //  - a synthetic-host link resolves to the FILE it stands for, not to the
    //    URL — `https://ghoztty-page/...` exists only inside this process, so a
    //    menu that copied it would be handing over something dead;
    //  - a `mailto:` and a same-document `#fragment` are DECLINED, and by
    //    position: they are right-clicked first, so anything they produced would
    //    sit where the web link's entry is asserted.
    {
        @setEvalBranchQuota(30_000);
        try tmp.dir.writeFile(.{
            .sub_path = "t826-two.html",
            .data = "<!doctype html><meta charset=\"utf-8\"><title>t826-two</title><p>two\n",
        });
        try tmp.dir.writeFile(.{ .sub_path = "t826-one.html", .data =
        \\<!doctype html><meta charset="utf-8"><title>t826</title>
        \\<a id="ext" href="https://example.com/x">out</a>
        \\<a id="local" href="t826-two.html">in</a>
        \\<a id="mail" href="mailto:a@b.c">mail</a>
        \\<a id="frag" href="#top">top</a>
        \\<a id="cmd" href="ghoztty://focus/dev">focus</a>
        \\<script>
        \\(function () {
        \\  window.rc = function (id) {
        \\    document.getElementById(id).dispatchEvent(
        \\      new MouseEvent("contextmenu", { bubbles: true, cancelable: true }));
        \\  };
        \\  var w = window.webkit && window.webkit.messageHandlers
        \\    && window.webkit.messageHandlers.viewerTOC;
        \\  if (!w) return;
        \\  w.postMessage({ type: "active", id: "t826-one" });
        \\})();
        \\</script>
        \\
        });
        const one_path = try std.fs.path.join(alloc, &.{ dir_path, "t826-one.html" });
        defer alloc.free(one_path);
        try pane.navigate(alloc, one_path);
        try waitFor(&msg, 30, struct {
            fn ready(p: *ViewerPane) bool {
                const a = p.active_heading orelse return false;
                return p.mode == .html and std.mem.eql(u8, a, "t826-one");
            }
        }.ready, &pane);

        // The two the shared script must turn away, then the one it must not.
        // `postMessage` delivery is ordered, so the web link's entry landing at
        // index 8 is the assertion that neither of the first two produced one.
        pane.executeScript(alloc, "rc('mail')");
        pane.executeScript(alloc, "rc('frag')");
        pane.executeScript(alloc, "rc('ext')");
        try waitFor(&msg, 30, struct {
            fn ready(p: *ViewerPane) bool {
                _ = p;
                return link_sink.?.entries.items.len >= 9;
            }
        }.ready, &pane);
        log.warn("t826: after three right-clicks entries={d}", .{sink.entries.items.len});
        try testing.expectEqual(@as(usize, 9), sink.entries.items.len);
        try testing.expectEqualStrings("menu-web:https://example.com/x", sink.entries.items[8]);

        // A link to the page's neighbour: the menu acts on the FILE, resolved
        // through the page host's own read grant.
        pane.executeScript(alloc, "rc('local')");
        try waitFor(&msg, 30, struct {
            fn ready(p: *ViewerPane) bool {
                _ = p;
                return link_sink.?.entries.items.len >= 10;
            }
        }.ready, &pane);
        const two_path = try std.fs.path.join(alloc, &.{ dir_path, "t826-two.html" });
        defer alloc.free(two_path);
        const want_local = try std.fmt.allocPrint(alloc, "menu-file:{s}", .{two_path});
        defer alloc.free(want_local);
        try testing.expectEqualStrings(want_local, sink.entries.items[9]);

        // And a `ghoztty://` link is a command, whose menu offers Focus and
        // Copy and nothing that opens a destination (`banner_link` owns that
        // shape; what is proven here is that the KIND survives the trip).
        pane.executeScript(alloc, "rc('cmd')");
        try waitFor(&msg, 30, struct {
            fn ready(p: *ViewerPane) bool {
                _ = p;
                return link_sink.?.entries.items.len >= 11;
            }
        }.ready, &pane);
        try testing.expectEqualStrings(
            "menu-command:ghoztty://focus/dev",
            sink.entries.items[10],
        );

        // The pane never moved: a right-click is not a navigation.
        try testing.expectEqual(content.Mode.html, pane.mode);
        try testing.expect(std.mem.endsWith(u8, pane.file_path.?, "t826-one.html"));

        // The BUNDLED template is the other half — same script, same bridge,
        // and the relative link that a click resolves against the viewed file
        // resolves the same way for the menu. The second one names a file that
        // does NOT exist, where the click reveals nothing: the menu still opens
        // (the page's own menu was already suppressed), on the path the link
        // meant.
        try pane.navigate(alloc, links_path);
        try waitFor(&msg, 30, struct {
            fn ready(p: *ViewerPane) bool {
                return p.page_loaded and p.mode == .markdown and p.documentRendered();
            }
        }.ready, &pane);
        pane.executeScript(alloc,
            \\document.querySelector('a[href="linked.md"]').dispatchEvent(
            \\  new MouseEvent("contextmenu", { bubbles: true, cancelable: true }))
        );
        try waitFor(&msg, 30, struct {
            fn ready(p: *ViewerPane) bool {
                _ = p;
                return link_sink.?.entries.items.len >= 12;
            }
        }.ready, &pane);
        const linked_path = try std.fs.path.join(alloc, &.{ dir_path, "linked.md" });
        defer alloc.free(linked_path);
        const want_doc = try std.fmt.allocPrint(alloc, "menu-file:{s}", .{linked_path});
        defer alloc.free(want_doc);
        try testing.expectEqualStrings(want_doc, sink.entries.items[11]);

        pane.executeScript(alloc,
            \\document.querySelector('a[href="nope-linked.md"]').dispatchEvent(
            \\  new MouseEvent("contextmenu", { bubbles: true, cancelable: true }))
        );
        try waitFor(&msg, 30, struct {
            fn ready(p: *ViewerPane) bool {
                _ = p;
                return link_sink.?.entries.items.len >= 13;
            }
        }.ready, &pane);
        const missing_path = try std.fs.path.join(alloc, &.{ dir_path, "nope-linked.md" });
        defer alloc.free(missing_path);
        const want_missing = try std.fmt.allocPrint(alloc, "menu-file:{s}", .{missing_path});
        defer alloc.free(want_missing);
        try testing.expectEqualStrings(want_missing, sink.entries.items[12]);

        // --------------------------------------------------------------
        // T928: the same menu for a link inside an IFRAME, and one inside
        // an iframe inside that
        // --------------------------------------------------------------
        //
        // An iframe's `postMessage` goes to the frame's own event, so every
        // hop above is re-proven for a document the web view's subscription
        // never hears from: the subframe blob installed, the frame was
        // adopted and subscribed, and the href resolved against the FRAME's
        // page. The nested page is the `ICoreWebView2Frame7` half, which the
        // web view's own `FrameCreated` does not report.
        //
        // And the negative that bounds it: a frame posting anything other
        // than a link menu is dropped. It is posted BEFORE a link right-click
        // in the same frame, and a frame's messages arrive in order, so by
        // the time the link's entry lands the stray message has either been
        // acted on or it never will be.
        try tmp.dir.writeFile(.{ .sub_path = "t928-deep.html", .data =
        \\<!doctype html><meta charset="utf-8"><title>t928-deep</title>
        \\<a id="deep" href="https://example.com/deep">deep</a>
        \\
        });
        try tmp.dir.writeFile(.{ .sub_path = "t928-inner.html", .data =
        \\<!doctype html><meta charset="utf-8"><title>t928-inner</title>
        \\<a id="ext" href="https://example.com/in-frame">out</a>
        \\<a id="nb" href="t826-two.html">in</a>
        \\<a id="mail" href="mailto:a@b.c">mail</a>
        \\<iframe id="g" src="t928-deep.html"></iframe>
        \\
        });
        try tmp.dir.writeFile(.{ .sub_path = "t928-outer.html", .data =
        \\<!doctype html><meta charset="utf-8"><title>t928</title>
        \\<script>
        \\window.rcf = function (doc, id) {
        \\  doc.getElementById(id).dispatchEvent(
        \\    new MouseEvent("contextmenu", { bubbles: true, cancelable: true }));
        \\};
        \\window.inner = function () {
        \\  return document.getElementById("f").contentDocument;
        \\};
        \\window.deep = function () {
        \\  return inner().getElementById("g").contentDocument;
        \\};
        \\window.ready = function () {
        \\  window.webkit.messageHandlers.viewerTOC.postMessage(
        \\    { type: "active", id: "t928-ready" });
        \\};
        \\</script>
        \\<iframe id="f" src="t928-inner.html" onload="ready()"></iframe>
        \\
        });
        const outer_path = try std.fs.path.join(alloc, &.{ dir_path, "t928-outer.html" });
        defer alloc.free(outer_path);
        try pane.navigate(alloc, outer_path);
        // The iframe's load event waits for ITS iframe, so ready means both
        // frames have documents.
        try waitFor(&msg, 30, struct {
            fn ready(p: *ViewerPane) bool {
                const a = p.active_heading orelse return false;
                return p.mode == .html and std.mem.eql(u8, a, "t928-ready");
            }
        }.ready, &pane);
        log.warn("t928: outer ready, live frames={d}", .{pane.frames.items.len});

        // The declined scheme first, then the web link: the web link landing
        // at index 13 is the assertion that the mailto produced nothing.
        pane.executeScript(alloc, "rcf(inner(), 'mail')");
        pane.executeScript(alloc, "rcf(inner(), 'ext')");
        try waitFor(&msg, 30, struct {
            fn ready(p: *ViewerPane) bool {
                _ = p;
                return link_sink.?.entries.items.len >= 14;
            }
        }.ready, &pane);
        log.warn("t928: iframe right-click entries={d}", .{sink.entries.items.len});
        try testing.expectEqual(@as(usize, 14), sink.entries.items.len);
        try testing.expectEqualStrings("menu-web:https://example.com/in-frame", sink.entries.items[13]);

        // A relative link in the frame resolves against the FRAME's page to
        // a real file, exactly as it would in the top-level page.
        pane.executeScript(alloc, "rcf(inner(), 'nb')");
        try waitFor(&msg, 30, struct {
            fn ready(p: *ViewerPane) bool {
                _ = p;
                return link_sink.?.entries.items.len >= 15;
            }
        }.ready, &pane);
        try testing.expectEqualStrings(want_local, sink.entries.items[14]);

        // The nested frame: only reachable through the frame's own
        // `FrameCreated`.
        pane.executeScript(alloc, "rcf(deep(), 'deep')");
        try waitFor(&msg, 30, struct {
            fn ready(p: *ViewerPane) bool {
                _ = p;
                return link_sink.?.entries.items.len >= 16;
            }
        }.ready, &pane);
        try testing.expectEqualStrings("menu-web:https://example.com/deep", sink.entries.items[15]);

        // The negative: a frame's non-link message is dropped. The inner
        // frame's own bridge carries it (its shim, not the top page's), and
        // the link right-click behind it is the ordering fence.
        pane.executeScript(alloc,
            \\document.getElementById("f").contentWindow.webkit.messageHandlers
            \\  .viewerTOC.postMessage({ type: "active", id: "from-frame" });
            \\rcf(inner(), 'ext');
        );
        try waitFor(&msg, 30, struct {
            fn ready(p: *ViewerPane) bool {
                _ = p;
                return link_sink.?.entries.items.len >= 17;
            }
        }.ready, &pane);
        try testing.expectEqualStrings("t928-ready", pane.active_heading.?);
        try testing.expectEqual(@as(usize, 17), sink.entries.items.len);
        try testing.expect(pane.frames.items.len >= 2);

        // T3055: navigating to a page with no iframes lets go of the old
        // page's frames on the navigation itself. Before, the references
        // were only pruned when the NEXT iframe was adopted (or the pane
        // closed), so this page - which has none - would hold both forever.
        try tmp.dir.writeFile(.{ .sub_path = "t3055-plain.html", .data =
        \\<!doctype html><meta charset="utf-8"><title>t3055</title>
        \\<p>no frames here</p>
        \\<script>
        \\window.webkit.messageHandlers.viewerTOC.postMessage(
        \\  { type: "active", id: "t3055-plain" });
        \\</script>
        \\
        });
        const plain_path = try std.fs.path.join(alloc, &.{ dir_path, "t3055-plain.html" });
        defer alloc.free(plain_path);
        try pane.navigate(alloc, plain_path);
        // Both halves, in whichever order they arrive: the plain page is up
        // (its own message) and the navigation completed (page_loaded is set
        // in the same handler that prunes).
        try waitFor(&msg, 30, struct {
            fn ready(p: *ViewerPane) bool {
                const a = p.active_heading orelse return false;
                return p.page_loaded and std.mem.eql(u8, a, "t3055-plain") and
                    p.frames.items.len == 0;
            }
        }.ready, &pane);
        log.warn("t3055: plain page up, live frames={d}", .{pane.frames.items.len});
        try testing.expectEqual(@as(usize, 0), pane.frames.items.len);
    }

    // ------------------------------------------------------------------
    // T3961: a selection copies with no toolbar — template AND website
    // ------------------------------------------------------------------
    //
    // Mac 51905d81f removed the Quote / Copy popover (T162 had ported its
    // Copy here), so a selection is plain browser selection and ctrl+C copies
    // it. Two claims, on both pages: selecting text mounts NO Ghoztty overlay,
    // and the browser's own copy command lands the passage on the SYSTEM
    // clipboard. The oracle is the native clipboard read back through
    // `GetClipboardData`.
    //
    // The copy is driven with CDP `Input.dispatchKeyEvent` carrying the
    // `copy` editing command — the command a real ctrl+C runs in the page,
    // since `viewer_accel.pageOwns` leaves that chord to the browser (its own
    // unit test pins the routing half). A hidden test window cannot take a
    // real keystroke, and focus emulation stands in for the focus a real
    // user's click would bring.
    //
    // Two pages, deliberately: the bundled markdown template and the loopback
    // `http://` page, because injection reaches both and a regression could
    // reach either.
    {
        // The clipboard is one machine-wide resource and this section's whole
        // verdict is what sits on it, so every process running this test takes
        // its turn (T850). Held only across the critical regions below, not the
        // navigations, so 32 concurrent binaries queue for seconds rather than
        // minutes.
        var clip_lock = ClipboardTestLock.init();
        defer clip_lock.deinit();

        // The lane runs on the real window station, so the user's clipboard is
        // saved and put back — a test that eats what they had copied is a
        // defect of its own. The restore takes the lock too: putting their
        // bytes back in the middle of ANOTHER process's poll is the same
        // clobber, just wearing a polite hat.
        // T2353: even the save is a clipboard open, so it queues for its turn
        // as well - an unlocked open lands in the middle of another lane's poll.
        const saved_clip = blk: {
            if (!clip_lock.take(&msg, clip_lock_timeout_ms)) return error.ClipboardTestLock;
            defer clip_lock.give();
            break :blk clipboardReadText(alloc);
        };
        defer {
            if (saved_clip) |s| {
                if (clip_lock.take(&msg, clip_lock_timeout_ms)) {
                    defer clip_lock.give();
                    clipboardWriteText(alloc, s);
                }
                alloc.free(s);
            }
        }

        try tmp.dir.writeFile(.{
            .sub_path = "copy.md",
            .data = "# Copy\n\nghoztty copied this passage\n",
        });
        const copy_path = try std.fs.path.join(alloc, &.{ dir_path, "copy.md" });
        defer alloc.free(copy_path);

        const cases = [_]struct {
            location: []const u8,
            needle: []const u8,
            tag: []const u8,
        }{
            .{ .location = copy_path, .needle = "ghoztty copied this passage", .tag = "md" },
            .{ .location = page_url, .needle = "the quick brown fox", .tag = "web" },
        };
        for (cases) |case| {
            try pane.navigate(alloc, case.location);
            try waitFor(&msg, 30, struct {
                fn ready(p: *ViewerPane) bool {
                    return p.page_loaded and p.documentRendered();
                }
            }.ready, &pane);

            // Re-issued after each navigation: cheap, and it leaves no question
            // of whether an emulation override survived the document swap.
            _ = web.callDevToolsProtocolMethod(
                std.unicode.utf8ToUtf16LeStringLiteral("Emulation.setFocusEmulationEnabled"),
                std.unicode.utf8ToUtf16LeStringLiteral("{\"enabled\":true}"),
                null,
            );
            _ = web.callDevToolsProtocolMethod(
                std.unicode.utf8ToUtf16LeStringLiteral("Browser.grantPermissions"),
                std.unicode.utf8ToUtf16LeStringLiteral(
                    "{\"permissions\":[\"clipboardReadWrite\",\"clipboardSanitizedWrite\"]}",
                ),
                null,
            );

            // The critical region: from the sentinel that establishes "the
            // needle is NOT on the clipboard yet" to the read that finds it
            // there, nothing else running this test may touch the clipboard.
            // 300s to get in, which is two orders of magnitude past what a
            // waiting turn costs and still bounded — a lane that hangs teaches
            // nobody anything (T850).
            if (!clip_lock.take(&msg, clip_lock_timeout_ms)) return error.ClipboardTestLock;
            defer clip_lock.give();

            clipboardWriteText(alloc, "t3961-sentinel");

            const driver = try selectionDriverJs(alloc, case.needle, case.tag);
            defer alloc.free(driver);
            pane.executeScript(alloc, driver);

            // The driver reports through the bridge once the passage is
            // selected, and says whether anything of ours mounted over it:
            // ":plain" is the only right answer since T3961, ":toolbar" would
            // mean the retired popover came back. The verdict rides in the id
            // so the failure names itself.
            const want_id = try std.fmt.allocPrint(alloc, "selected-{s}:plain", .{case.tag});
            defer alloc.free(want_id);
            var press_timer = try std.time.Timer.start();
            while (press_timer.read() < 30 * std.time.ns_per_s) {
                while (w32.PeekMessageW(&msg, null, 0, 0, w32.PM_REMOVE) != 0) {
                    _ = w32.TranslateMessage(&msg);
                    _ = w32.DispatchMessageW(&msg);
                }
                if (pane.active_heading) |a| {
                    // Any report from this page's driver ends the wait; the
                    // exact-match assert below then names a toolbar.
                    const prefix_len = std.mem.indexOfScalar(u8, want_id, ':').? + 1;
                    if (std.mem.startsWith(u8, a, want_id[0..prefix_len])) break;
                }
                std.Thread.sleep(10 * std.time.ns_per_ms);
            }
            log.warn("copy[{s}]: selection report={?s}", .{ case.tag, pane.active_heading });
            try testing.expectEqualStrings(want_id, pane.active_heading.?);

            // ctrl+C, as the page sees it: the `copy` editing command on a
            // key-down. Chromium runs the command and writes the clipboard
            // from the browser process, the same path a real keystroke takes.
            _ = web.callDevToolsProtocolMethod(
                std.unicode.utf8ToUtf16LeStringLiteral("Input.dispatchKeyEvent"),
                std.unicode.utf8ToUtf16LeStringLiteral(
                    "{\"type\":\"rawKeyDown\",\"modifiers\":2,\"key\":\"c\",\"code\":\"KeyC\"," ++
                        "\"windowsVirtualKeyCode\":67,\"commands\":[\"copy\"]}",
                ),
                null,
            );
            _ = web.callDevToolsProtocolMethod(
                std.unicode.utf8ToUtf16LeStringLiteral("Input.dispatchKeyEvent"),
                std.unicode.utf8ToUtf16LeStringLiteral(
                    "{\"type\":\"keyUp\",\"modifiers\":2,\"key\":\"c\",\"code\":\"KeyC\"," ++
                        "\"windowsVirtualKeyCode\":67}",
                ),
                null,
            );

            // Now the system clipboard. Asynchronous on the browser side, so
            // poll — and keep pumping, the write completion still needs the
            // message loop.
            var clip_timer = try std.time.Timer.start();
            var copied: ?[]u8 = null;
            defer if (copied) |c_| alloc.free(c_);
            while (clip_timer.read() < 30 * std.time.ns_per_s) {
                while (w32.PeekMessageW(&msg, null, 0, 0, w32.PM_REMOVE) != 0) {
                    _ = w32.TranslateMessage(&msg);
                    _ = w32.DispatchMessageW(&msg);
                }
                if (clipboardReadText(alloc)) |text| {
                    if (std.mem.eql(u8, text, case.needle)) {
                        copied = text;
                        break;
                    }
                    alloc.free(text);
                }
                std.Thread.sleep(50 * std.time.ns_per_ms);
            }
            log.warn("copy[{s}]: clipboard={?s}", .{ case.tag, copied });
            if (copied == null) {
                // A process outside this test sitting on the clipboard makes
                // both the browser's write and our read fail, and that is a
                // fact about the box, not about the copy (T2231: one
                // did for ~22 hours on 2026-10-27, 70 red lanes). Name it and
                // skip this oracle only - the button count above was still
                // asserted. Any other empty result is still a failure.
                const h = clipboard_open.holder();
                if (h.isBoxCondition()) {
                    log.warn(
                        "SKIPPED copy[{s}] clipboard oracle: {s} " ++
                            "(holder={s} pid={d} image='{s}' last_error={d}) (T2231/T2346/T2351)",
                        .{ case.tag, h.boxConditionText(), @tagName(h.kind), h.pid, h.image(), h.last_error },
                    );
                    continue;
                }
                log.err("copy[{s}]: nothing landed and the clipboard holder is {s} (last_error={d})", .{ case.tag, @tagName(h.kind), h.last_error });
            }
            try testing.expect(copied != null);
            try testing.expectEqualStrings(case.needle, copied.?);
        }
    }

    // ------------------------------------------------------------------
    // T463: a git diff, rendered by the same page
    // ------------------------------------------------------------------
    //
    // The whole chain with nothing stubbed: a real repository, the real
    // worker running real `git` off the message loop, the real payloads, and
    // the real `diff.js` building rows in the real document — asserted by
    // reading the DOM back, which is the only oracle that can tell "the page
    // rendered a diff" from "the pane logged that it pushed one". The
    // acceptance script outside can only read the log line; this is the half
    // that proves the log line was true.
    //
    // Its own throwaway repository: the counts have to be KNOWN.
    {
        var diff_tmp = testing.tmpDir(.{});
        defer diff_tmp.cleanup();
        try diff_tmp.dir.writeFile(.{ .sub_path = "tracked.txt", .data = "one\ntwo\n" });
        const diff_dir = try diff_tmp.dir.realpathAlloc(alloc, ".");
        defer alloc.free(diff_dir);

        if (!gitInitTestRepo(alloc, diff_dir)) {
            log.warn("T463: no throwaway repo on this box; the diff arm is skipped", .{});
        } else {
            // One tracked file modified, one file never added: two entries in
            // two different sections, which is also the assertion that the
            // untracked leg synthesizes a patch git will not produce.
            try diff_tmp.dir.writeFile(.{ .sub_path = "tracked.txt", .data = "one\ntwo\nthree\n" });
            try diff_tmp.dir.writeFile(.{ .sub_path = "loose.txt", .data = "new\nfile\n" });

            // `git-status` without its colon: the canonical form is what the
            // pane must store, since that is what `+list` reports and what the
            // manifest restores.
            try pane.navigate(alloc, "git-status");
            pane.applyOpenMetadata(alloc, .{
                .location = "git-status:",
                .origin_directory = diff_dir,
            });
            try testing.expectEqual(content.Mode.diff, pane.mode);
            try testing.expectEqualStrings("git-status:", pane.location.?);
            try testing.expectEqualStrings("Working tree", pane.title.?);
            // The origin directory is applied AFTER the navigate that will use
            // it, exactly as the real open path orders the two — which is safe
            // because the listing is not asked for until the template has
            // finished loading, several message-loop turns later.
            //
            // The listing and then the patch: two worker round trips, each
            // landing as a posted message this pump has to deliver.
            try waitFor(&msg, 30, struct {
                fn ready(p: *ViewerPane) bool {
                    const probe = if (p.diff_probe) |*d| d else return false;
                    return p.page_loaded and p.diff_pushed and
                        probe.files.items.len == 2 and
                        probe.patch_path != null and !probe.busy();
                }
            }.ready, &pane);

            const probe = &pane.diff_probe.?;
            try testing.expectEqualStrings(diff_dir, probe.repo.?);
            // The patch's one reader has run, so its bytes are gone (T3039):
            // retained, a large patch held up to 8 MB per pane until the next
            // one. Which file it was for is still known.
            try testing.expect(probe.patch == null);
            try testing.expect(probe.patch_path != null);
            // Sections, and which side each file came from.
            var saw_unstaged = false;
            var saw_untracked = false;
            for (probe.files.items) |f| {
                if (f.origin == .unstaged and std.mem.eql(u8, f.path, "tracked.txt")) {
                    saw_unstaged = true;
                    try testing.expectEqual(@as(u32, 1), f.additions);
                }
                if (f.origin == .untracked and std.mem.eql(u8, f.path, "loose.txt")) {
                    saw_untracked = true;
                    // Counted by READING the file — git will not diff it.
                    try testing.expectEqual(@as(u32, 2), f.additions);
                }
            }
            try testing.expect(saw_unstaged);
            try testing.expect(saw_untracked);

            // ...and the page drew it. `.d-file` is the file card, `.d-line`
            // its rows, `.d-add` an added line: a payload that never arrived,
            // or arrived as a JS syntax error, leaves all three at zero.
            const Probe = struct {
                done: bool = false,
                ok: bool = false,
                text: [256]u8 = undefined,
                len: usize = 0,

                fn onDone(p: *@This(), result: com.HRESULT, value: ?[*:0]const u16) com.HRESULT {
                    p.done = true;
                    p.ok = !com.failed(result);
                    if (value) |v| {
                        const span = std.mem.span(v);
                        // Bounded (T990): the probe's value is whatever the page
                        // handed back, and `p.text` is a fixed 256 bytes.
                        p.len = utf16_text.toUtf8Truncating(&p.text, span);
                    }
                    return com.S_OK;
                }
            };
            const ProbeHandler = com.Callback(iface.IID_ExecuteScriptCompletedHandler, Probe.onDone);
            const js =
                \\(function () {
                \\  var root = document.querySelector(".viewer-diff-root");
                \\  if (!root) return "no-root";
                \\  return [
                \\    root.querySelectorAll(".d-file").length,
                \\    root.querySelectorAll(".d-line, .d-pair").length > 0,
                \\    root.querySelectorAll(".d-add").length > 0,
                \\    (root.querySelector(".d-summary") || {}).textContent || ""
                \\  ].join("|");
                \\})()
            ;
            const wide = try std.unicode.utf8ToUtf16LeAllocZ(alloc, js);
            defer alloc.free(wide);
            var dom: Probe = .{};
            const handler = try ProbeHandler.create(alloc, &dom);
            defer handler.release();
            try testing.expect(web.executeScript(wide.ptr, @ptrCast(handler)));
            var dom_timer = try std.time.Timer.start();
            while (dom_timer.read() < 15 * std.time.ns_per_s and !dom.done) {
                while (w32.PeekMessageW(&msg, null, 0, 0, w32.PM_REMOVE) != 0) {
                    _ = w32.TranslateMessage(&msg);
                    _ = w32.DispatchMessageW(&msg);
                }
                std.Thread.sleep(10 * std.time.ns_per_ms);
            }
            try testing.expect(dom.done);
            try testing.expect(dom.ok);
            // Loud on success too: "78 tests passed" cannot say whether this
            // one talked to a browser (the T372/T162 convention).
            log.warn("T463 diff DOM: {s}", .{dom.text[0..dom.len]});
            const got = dom.text[0..dom.len];
            try testing.expect(std.mem.startsWith(u8, got, "\"1|true|true|"));
            // The header names the whole diff, not just the open file.
            try testing.expect(std.mem.indexOf(u8, got, "Working tree") != null);
            try testing.expect(std.mem.indexOf(u8, got, "2 files") != null);
            // ----------------------------------------------------------
            // T595: the diff sheet's fonts, measured on this rendered page
            // ----------------------------------------------------------
            //
            // `diff.css` was left out of T386 because nothing on Windows read
            // it yet, and it kept the macOS-only stacks: `-apple-system …
            // sans-serif` for the chrome and `ui-monospace, "SF Mono", …,
            // monospace` for the code. None of the named faces resolve here, so
            // every one of them fell through to the GENERIC keyword — Arial for
            // the sans rules and Courier New for the mono ones — inside a window
            // whose chrome is Segoe UI and whose terminal is Cascadia.
            //
            // Same oracle as T386, for the same reason: reading the stack back
            // out of the stylesheet only proves what we typed, so the page
            // measures each rule's COMPUTED stack on a canvas and compares it
            // against the generic answer and against the real Windows faces.
            // The diff above is a live one over a real repo, so five of the six
            // rules are read off elements the renderer actually built; `.d-stub`
            // only appears on a binary or empty patch, so the probe makes one
            // and lets the same sheet style it.
            {
                const font_js =
                    \\(function () {
                    \\  var root = document.querySelector(".viewer-diff-root");
                    \\  if (!root) return "no-root";
                    \\  var c = document.createElement("canvas").getContext("2d");
                    \\  function width(f) {
                    \\    c.font = "16px " + f;
                    \\    return c.measureText("Quote Copy Segoe 12345").width;
                    \\  }
                    \\  function stack(sel) {
                    \\    var el = root.querySelector(sel);
                    \\    if (!el) {
                    \\      el = document.createElement("div");
                    \\      el.className = sel.slice(1);
                    \\      root.appendChild(el);
                    \\    }
                    \\    return getComputedStyle(el).fontFamily;
                    \\  }
                    \\  function sans(sel) {
                    \\    var f = stack(sel);
                    \\    return width(f) !== width("Arial") && (
                    \\      width(f) === width('"Segoe UI"') ||
                    \\      width(f) === width('"Segoe UI Variable Text"') ||
                    \\      width(f) === width('"Segoe UI Variable"'));
                    \\  }
                    \\  function mono(sel) {
                    \\    var f = stack(sel);
                    \\    return width(f) !== width('"Courier New"') && (
                    \\      width(f) === width("Consolas") ||
                    \\      width(f) === width('"Cascadia Mono"'));
                    \\  }
                    \\  return [
                    \\    sans(".viewer-diff-root"), sans(".d-stub"),
                    \\    mono(".d-status"), mono(".d-path"),
                    \\    mono(".d-file-counts"), mono(".d-body")
                    \\  ].join(",");
                    \\})()
                ;
                const font_wide = try std.unicode.utf8ToUtf16LeAllocZ(alloc, font_js);
                defer alloc.free(font_wide);
                var fonts: Probe = .{};
                const font_handler = try ProbeHandler.create(alloc, &fonts);
                defer font_handler.release();
                try testing.expect(web.executeScript(font_wide.ptr, @ptrCast(font_handler)));
                var font_timer = try std.time.Timer.start();
                while (font_timer.read() < 15 * std.time.ns_per_s and !fonts.done) {
                    while (w32.PeekMessageW(&msg, null, 0, 0, w32.PM_REMOVE) != 0) {
                        _ = w32.TranslateMessage(&msg);
                        _ = w32.DispatchMessageW(&msg);
                    }
                    std.Thread.sleep(10 * std.time.ns_per_ms);
                }
                try testing.expect(fonts.done);
                try testing.expect(fonts.ok);
                // Loud on success as well as failure, the T386 rule: "the fonts
                // are right" cannot be read off a pass count.
                log.warn("T595 diff font probe: {s}", .{fonts.text[0..fonts.len]});
                try testing.expectEqualStrings(
                    "\"true,true,true,true,true,true\"",
                    fonts.text[0..fonts.len],
                );
            }
        }
    }
}

/// Test-only: turn `dir` into its own throwaway git repository, with one
/// commit so `HEAD` resolves. False when git is not on this box or any step
/// failed — the caller then skips the half of the test that needs a repo
/// rather than running git against whatever repository `dir` sits inside.
///
/// `-c user.*` on the command line rather than in the repo config: the box's
/// global identity may be anything, and a commit that fails for want of one
/// would look like a bug in the code under test.
fn gitInitTestRepo(alloc: Allocator, dir: []const u8) bool {
    const runs = [_][]const []const u8{
        &.{ "git", "-C", dir, "init", "--initial-branch=main" },
        &.{ "git", "-C", dir, "add", "-A" },
        &.{
            "git",                        "-C",
            dir,                          "-c",
            "user.name=ghoztty test",     "-c",
            "user.email=test@ghoztty",    "commit",
            "--allow-empty",              "-m",
            "throwaway",
        },
    };
    var buf: [4096]u8 = undefined;
    for (runs) |argv| {
        _ = git_run.capture(alloc, argv, &buf) orelse return false;
    }
    // Proof rather than hope: the root git now reports for `dir` must BE `dir`.
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const argv = viewer_worktree.rootArgv(0, dir);
    const out = git_run.capture(alloc, &argv, &buf) orelse return false;
    const root = viewer_worktree.parseRoot(&root_buf, out) orelse return false;
    return std.ascii.eqlIgnoreCase(root, dir);
}

/// A window's OWN visibility bit (T160's oracle). NOT `IsWindowVisible`,
/// which also requires every ancestor to be visible — the live tests' top-
/// level window is deliberately never shown, so that answer is always false
/// here regardless of what `place` did.
fn shownByStyle(hwnd: w32.HWND) bool {
    const style: usize = @bitCast(w32.GetWindowLongPtrW(hwnd, w32.GWL_STYLE));
    return style & w32.WS_VISIBLE_STYLE != 0;
}

/// Test-only: the JS that selects one passage the way a user's drag would
/// (T3961). It polls for the paragraph carrying `needle` (which is also how it
/// waits out the template's async render), makes a live selection over it,
/// raises the `mouseup` the retired toolbar used to listen for, and a moment
/// later reports through the bridge as `selected-<tag>:plain`, or
/// `selected-<tag>:toolbar` if any Ghoztty overlay (`[data-ghoztty-ui]`)
/// mounted over the page in answer.
fn selectionDriverJs(
    alloc: Allocator,
    needle: []const u8,
    tag: []const u8,
) ![]u8 {
    const template =
        \\(function () {
        \\  var tries = 0;
        \\  var timer = setInterval(function () {
        \\    tries += 1;
        \\    if (tries > 400) { clearInterval(timer); return; }
        \\    var all = document.querySelectorAll("p");
        \\    var target = null;
        \\    for (var i = 0; i < all.length; i++) {
        \\      if (all[i].textContent.indexOf("@NEEDLE@") !== -1) { target = all[i]; break; }
        \\    }
        \\    if (!target) return;
        \\    clearInterval(timer);
        \\    var range = document.createRange();
        \\    range.selectNodeContents(target);
        \\    var sel = window.getSelection();
        \\    sel.removeAllRanges();
        \\    sel.addRange(range);
        \\    document.dispatchEvent(new MouseEvent("mouseup", { bubbles: true }));
        \\    setTimeout(function () {
        \\      var host = document.querySelector("[data-ghoztty-ui]");
        \\      window.webkit.messageHandlers.viewerTOC.postMessage(
        \\        { type: "active", id: "selected-@TAG@:" + (host ? "toolbar" : "plain") });
        \\    }, 100);
        \\  }, 25);
        \\})();
    ;
    const with_needle = try std.mem.replaceOwned(u8, alloc, template, "@NEEDLE@", needle);
    defer alloc.free(with_needle);
    return try std.mem.replaceOwned(u8, alloc, with_needle, "@TAG@", tag);
}

/// Test-only: the system clipboard's current text, owned by the caller, or
/// null when it holds none. The live copy test's oracle — the toolbar's whole
/// job is landing bytes HERE, outside the browser process.
///
/// The open is retried (`clipboard_open`, T850): another process holding the
/// clipboard for a few milliseconds is routine, and a single refused attempt
/// here reads as "the copy never landed" — which is the failure this test's
/// whole verdict rests on.
fn clipboardReadText(alloc: Allocator) ?[]u8 {
    if (!clipboard_open.open(null)) return null;
    defer _ = w32.CloseClipboard();
    const hglobal = w32.GetClipboardData(w32.CF_UNICODETEXT) orelse return null;
    const ptr = w32.GlobalLock(hglobal) orelse return null;
    defer _ = w32.GlobalUnlock(hglobal);
    const wptr: [*]const u16 = @ptrCast(@alignCast(ptr));
    var wlen: usize = 0;
    while (wptr[wlen] != 0) wlen += 1;
    return std.unicode.utf16LeToUtf8Alloc(alloc, wptr[0..wlen]) catch null;
}

/// Put text on the system clipboard: the link menu's Copy (T826), and in the
/// live test the sentinel before each press plus the user's own contents back
/// afterwards. Mirrors the write in `Surface.completeClipboardRequest`
/// (SetClipboardData owns the HGLOBAL on success; on any earlier failure we
/// free it ourselves).
///
/// No `clipboard-write = ask` gate, and deliberately: that config exists for a
/// PROGRAM writing the clipboard behind the user's back, and this is the user's
/// own menu choice — the same call `BannerOverlay.copyLink` makes with
/// `confirm = false`.
///
/// The open is retried (`clipboard_open`, T850). Without it, a link Copy issued
/// in the few milliseconds another process holds the clipboard silently did
/// nothing, which the user cannot tell from a broken menu item. It also claims
/// the app's clipboard owner window (T992): passing no owner leaves the
/// empty-then-set pair below open to another app writing between the two.
pub fn clipboardWriteText(alloc: Allocator, text: []const u8) void {
    const utf16 = std.unicode.utf8ToUtf16LeAlloc(alloc, text) catch return;
    defer alloc.free(utf16);
    const byte_size = (utf16.len + 1) * @sizeOf(u16);
    const hglobal = w32.GlobalAlloc(w32.GMEM_MOVEABLE, byte_size) orelse return;
    const dst = w32.GlobalLock(hglobal) orelse {
        _ = w32.GlobalFree(hglobal);
        return;
    };
    const dst16: [*]u16 = @ptrCast(@alignCast(dst));
    @memcpy(dst16[0..utf16.len], utf16);
    dst16[utf16.len] = 0;
    _ = w32.GlobalUnlock(hglobal);
    if (!clipboard_open.open(null)) {
        _ = w32.GlobalFree(hglobal);
        return;
    }
    defer _ = w32.CloseClipboard();
    _ = w32.EmptyClipboard();
    if (w32.SetClipboardData(w32.CF_UNICODETEXT, hglobal) == null) {
        _ = w32.GlobalFree(hglobal);
    }
}

/// Test-only: the box-wide clipboard turn-taking lock (T850). It lives in its
/// own module since T2353, so the other clipboard tests take the SAME lock.
const ClipboardTestLock = @import("clipboard_test_lock.zig").ClipboardTestLock;
const clip_lock_timeout_ms = @import("clipboard_test_lock.zig").default_timeout_ms;

/// Pump the message loop until `ready` says so, or FAIL.
///
/// A viewer test's every oracle is something a browser process does on the
/// message loop, so "wait" here can never be a sleep: the callbacks that
/// deliver the answer only run while messages are being dispatched.
///
/// The failure is the point. This used to fall out of its loop and return `void`
/// on timeout, so a wait that never came true was reported by whatever assertion
/// happened to follow it — T860's live popup flake surfaced as `expected 1,
/// found 0` on a length, thirty seconds and one silent timeout away from the
/// thing that actually went wrong, and three tasks in a row could not read it.
/// A cheap fold of everything a `waitFor` predicate reads off the pane, plus
/// `wait_progress`, so a wait can tell "still working, just slowly" from
/// "wedged" (T1170). The counter is what carries a SINGLE-step wait: a
/// navigation moves no other observable field until the moment it completes,
/// so without it the stillness bound would be a wall-clock bound again for
/// precisely the wait that is hardest to bound.
fn waitSignature(p: *const ViewerPane) u64 {
    var h = std.hash.Wyhash.init(0);
    h.update(&[_]u8{
        @intFromEnum(p.state),
        @intFromEnum(p.mode),
        @intFromBool(p.page_loaded),
        @intFromBool(p.diff_pushed),
        @intFromBool(p.visible),
        @intFromBool(p.focused),
        @intFromBool(p.controller != null),
        @intFromBool(p.failure != null),
    });
    h.update(std.mem.asBytes(&p.wait_progress));
    h.update(std.mem.asBytes(&p.zoom_factor));
    if (p.title) |t| h.update(t);
    if (p.location) |l| h.update(l);
    if (p.file_path) |f| h.update(f);
    if (p.diff_probe) |*d| {
        const files = d.files.items.len;
        h.update(std.mem.asBytes(&files));
        h.update(&[_]u8{
            @intFromBool(d.patch_path != null),
            @intFromBool(d.busy()),
        });
        if (d.patch_path) |pp| h.update(pp);
    }
    return h.final();
}

/// Everything `waitSignature` folds, spelled out, for the one moment it
/// matters: the line a timeout prints. A predicate is a closure and cannot be
/// decomposed, but every value one of them can read is here, so "which part of
/// the wait was unsatisfied" is answerable from the log rather than from a
/// re-run (T1170).
fn logWaitState(p: *const ViewerPane) void {
    if (p.diff_probe) |*d| {
        log.warn(
            "waitFor: state={s} mode={s} page_loaded={} diff_pushed={} controller={} failure={} " ++
                "callbacks={d} title={?s} location={?s} " ++
                "diff{{repo={?s} files={d} patch={} busy={} for={d}ms " ++
                "spawns={d} completions={d} deferred={d} want_listing={} want_patch={?s}}}",
            .{
                @tagName(p.state),    @tagName(p.mode),  p.page_loaded,        p.diff_pushed,
                p.controller != null, p.failure != null, p.wait_progress,
                p.title,              p.location,
                d.repo,               d.files.items.len, d.patch_path != null, d.busy(),
                d.busyForMs(),        d.spawns,          d.completions,        d.deferred,
                d.want_listing,       d.want_patch,
            },
        );
        // And what that adds up to, so the reader is handed a conclusion rather
        // than a row of numbers (T1654). Three states are worth naming, because
        // each sends you somewhere different: a worker still out is git being
        // slow or wedged, a worker that landed with no completion is a message
        // that never arrived, and a probe that has never once been idle is a
        // re-issue chain — which no wait requiring `!busy()` can outlast.
        if (d.busy()) {
            if (d.deferred > 0 and d.completions > 0) {
                log.warn(
                    "waitFor: the diff probe has not been idle for one message-loop turn: " ++
                        "{d} spawns, {d} completions, {d} deferred re-issues - a wait on !busy() " ++
                        "cannot be satisfied while requests keep queueing behind the worker",
                    .{ d.spawns, d.completions, d.deferred },
                );
            } else {
                log.warn(
                    "waitFor: a diff worker has been out for {d}ms ({d} spawns, {d} completions) - " ++
                        "git is still running, or its completion was never delivered",
                    .{ d.busyForMs(), d.spawns, d.completions },
                );
            }
        } else if (d.spawns > d.completions) {
            log.warn(
                "waitFor: {d} diff spawns but only {d} completions, and no worker is out - " ++
                    "an answer was dropped",
                .{ d.spawns, d.completions },
            );
        }
    } else {
        log.warn(
            "waitFor: state={s} mode={s} page_loaded={} diff_pushed={} controller={} failure={} " ++
                "callbacks={d} title={?s} location={?s} diff=none",
            .{
                @tagName(p.state),    @tagName(p.mode),  p.page_loaded,   p.diff_pushed,
                p.controller != null, p.failure != null, p.wait_progress, p.title,
                p.location,
            },
        );
    }
}

/// A wait that ran out is a failure with a name.
///
/// The diagnostic is a `warn`, not an `err`, on purpose: the FAILURE is the
/// returned `error.WaitForTimeout`, and an `err` from the same event makes the
/// zig test runner report "logged errors" as a second, differently-worded
/// failure for the same thing — the sort of extra top line T1170 says sends the
/// reader chasing the wrong name. It also lets the negative tests below
/// exercise the timeout path without failing the lane they run in.
///
/// The deadline is IDLE time, not wall clock (T1170). `timeout_s` is how long
/// the pane may sit completely still; every observable change to it starts the
/// count again, up to a hard ceiling of `timeout_s * stall_ceiling_factor`. The
/// old wall-clock bound measured the wrong thing: this test binary runs 5000+
/// tests beside a live WebView2, so a wait on two worker round trips could run
/// out of seconds while both round trips were plainly still arriving, and the
/// lane went red for load rather than for a defect. Waiting on stillness fails
/// a wedge just as fast — a wedged pane is still from the first tick — without
/// failing a slow box.
/// What the web view has actually COMMITTED, read off the runtime rather than
/// the pane's own bookkeeping (T1735) — `navigate` writes `location` before
/// the browser has moved at all. Owned by `testing.allocator`.
fn testCommittedSource(p: *ViewerPane) ?[]u8 {
    const c = p.controller orelse return null;
    const web = c.coreWebView() orelse return null;
    defer web.release();
    return sourceUtf8(testing.allocator, web);
}

/// Set once the T1735 race was seen, so its line is logged once per run.
var t1735_stale_logged = false;

fn waitFor(
    msg: *w32.MSG,
    timeout_s: u64,
    ready: *const fn (*ViewerPane) bool,
    pane: *ViewerPane,
) !void {
    const stall_ceiling_factor = 8;
    const stall_ns = timeout_s * std.time.ns_per_s;
    const ceiling_ns = stall_ns * stall_ceiling_factor;

    var total = try std.time.Timer.start();
    var still = try std.time.Timer.start();
    var signature = waitSignature(pane);

    while (still.read() < stall_ns and total.read() < ceiling_ns) {
        while (w32.PeekMessageW(msg, null, 0, 0, w32.PM_REMOVE) != 0) {
            _ = w32.TranslateMessage(msg);
            _ = w32.DispatchMessageW(msg);
        }
        if (ready(pane)) return;
        const now = waitSignature(pane);
        if (now != signature) {
            signature = now;
            still.reset();
        }
        std.Thread.sleep(10 * std.time.ns_per_ms);
    }
    // One last look after the deadline: a predicate that came true inside the
    // final sleep is not a timeout, and calling it one would trade the old
    // silent failure for a new flaky one.
    while (w32.PeekMessageW(msg, null, 0, 0, w32.PM_REMOVE) != 0) {
        _ = w32.TranslateMessage(msg);
        _ = w32.DispatchMessageW(msg);
    }
    if (ready(pane)) return;
    const elapsed_ms = total.read() / std.time.ns_per_ms;
    const still_ms = still.read() / std.time.ns_per_ms;
    log.warn(
        "waitFor: nothing satisfied the wait; pane still for {d}ms (bound {d}s), {d}ms total{s}",
        .{
            still_ms,
            timeout_s,
            elapsed_ms,
            if (total.read() >= ceiling_ns) " - HIT THE CEILING, the pane kept changing but never satisfied the predicate" else "",
        },
    );
    logWaitState(pane);
    return error.WaitForTimeout;
}

/// Dispatch messages for a fixed span with nothing to wait FOR — the negative
/// half of `waitFor`. Proving something does NOT happen needs the window in
/// which it would have happened to actually elapse, and a `WM_TIMER` only
/// exists while somebody is pumping (T400).
fn pumpFor(msg: *w32.MSG, ms: u64) void {
    var timer = std.time.Timer.start() catch return;
    while (timer.read() < ms * std.time.ns_per_ms) {
        while (w32.PeekMessageW(msg, null, 0, 0, w32.PM_REMOVE) != 0) {
            _ = w32.TranslateMessage(msg);
            _ = w32.DispatchMessageW(msg);
        }
        std.Thread.sleep(5 * std.time.ns_per_ms);
    }
}

/// A loopback HTTP server serving one page, for the live bridge test.
///
/// A real `http://` origin is the point — `file://` and the bundled template
/// are both pages we author, and P2's claim is about the ones we do not. A
/// socket on 127.0.0.1 gives that without a network.
/// Give an accepted test-server connection a bounded receive timeout (T430).
///
/// Chromium **preconnects**: it opens sockets to an origin speculatively and
/// may send nothing on them at all. A serving loop that blocks in `recv` on one
/// of those is stuck until Chromium's own idle timer closes it — measured at
/// ~3 minutes of a completely blocked wait (zero CPU) in the agent lane, and
/// unbounded if the browser process itself is wedged. While it is stuck it is
/// not in `accept()`, so the shutdown poke in `stop()` cannot reach it either
/// and `join()` waits with it.
///
/// A timeout turns all of that into "no request arrived, close it, loop".
/// `SOL_SOCKET`/`SO_RCVTIMEO` are not in zig's `ws2_32` bindings; on Windows
/// the value is a `DWORD` of milliseconds (not a `timeval`).
fn setRecvTimeout(handle: std.posix.socket_t, ms: u32) void {
    const SOL_SOCKET: i32 = 0xffff;
    const SO_RCVTIMEO: i32 = 0x1006;
    _ = std.os.windows.ws2_32.setsockopt(
        handle,
        SOL_SOCKET,
        SO_RCVTIMEO,
        @ptrCast(&ms),
        @sizeOf(u32),
    );
}

const TestPage = struct {
    server: std.net.Server,
    port: u16,
    thread: std.Thread,
    /// Set before the wake-up connection below, so the serving thread knows the
    /// connection it just accepted is the shutdown poke and not a request.
    stopping: std.atomic.Value(bool) = .init(false),

    /// The page posts through the WebKit path the SHARED viewer JS uses, so
    /// this is the shim under test rather than a WebView2 call written to pass.
    /// The second message carries `links.js`'s own install guard, which is how
    /// one round trip proves the shim AND a shared script arrived — and says
    /// whether the retired selection toolbar rode along (T3961: it must not).
    const html =
        \\<!doctype html><meta charset="utf-8"><title>t375</title>
        \\<p id="p">the quick brown fox</p>
        \\<script>
        \\(function () {
        \\  var w = window.webkit && window.webkit.messageHandlers
        \\    && window.webkit.messageHandlers.viewerTOC;
        \\  if (!w) return;
        \\  w.postMessage({ type: "headings", items: [
        \\    { id: "one", text: "One", level: 1 },
        \\    { id: "two", text: "Two", level: 2 }] });
        \\  w.postMessage({ type: "active",
        \\    id: (window.__ghozttyLinks ? "blob-ran" : "blob-missing") +
        \\      (window.__ghozttySelection ? "+toolbar" : "") });
        \\})();
        \\</script>
        \\
    ;

    /// Initializes IN PLACE: the serving thread is handed `&self.server`, so
    /// the struct has to already be at its final address. Returning one by
    /// value would leave that pointer aimed at a dead stack slot.
    fn start(self: *TestPage) !void {
        const addr = try std.net.Address.parseIp("127.0.0.1", 0);
        self.server = try addr.listen(.{ .reuse_address = true });
        errdefer self.server.deinit();
        self.port = self.server.listen_address.getPort();
        self.stopping = .init(false);
        self.thread = try std.Thread.spawn(thread_stack.config, serve, .{self});
    }

    /// T430: **wake the accept, then close** — never close and hope.
    ///
    /// Closing a listening socket that another thread is blocked in `accept()`
    /// on is explicitly unsupported on Windows: `closesocket` is documented not
    /// to signal a blocking call pending on the socket in a different thread,
    /// so the accept can sit there forever and `join()` never returns. That is
    /// a hang with zero CPU and no output — the exact shape that made two
    /// standing-floor lanes unreadable. Sending it a real connection is what
    /// makes the wake-up deterministic, and it is already the house idiom
    /// (`keepalive.zig`, `link_control.zig`, `self_update.zig` all do this).
    fn stop(self: *TestPage) void {
        self.stopping.store(true, .monotonic);
        if (std.net.tcpConnectToAddress(self.server.listen_address)) |s| s.close() else |_| {}
        self.thread.join();
        self.server.deinit();
    }

    /// `socket_rw`, not `Stream.read`/`Stream.writeAll`.
    ///
    /// Those go through `ReadFile`/`WriteFile` with a null `OVERLAPPED`, and
    /// zig creates its sockets with `WSA_FLAG_OVERLAPPED` — which makes every
    /// call fail with `ERROR_INVALID_PARAMETER (87)`. That is T89b's finding
    /// and `socket_rw.readStream`/`writeAllStream` are the house answer to it;
    /// this test hit the same wall and uses them rather than growing a fourth
    /// private copy of `recv`.
    fn serve(self: *TestPage) void {
        while (true) {
            const conn = self.server.accept() catch return;
            defer conn.stream.close();
            if (self.stopping.load(.monotonic)) return;
            setRecvTimeout(conn.stream.handle, 2000);

            // Drain the request line and headers. A socket closed with unread
            // data in its receive buffer is RESET rather than shut down, and
            // the reset takes our response with it.
            var buf: [4096]u8 = undefined;
            var total: usize = 0;
            while (total < buf.len) {
                const n = socket_rw.readStream(conn.stream, buf[total..]) catch break;
                if (n == 0) break;
                total += n;
                if (std.mem.indexOf(u8, buf[0..total], "\r\n\r\n") != null) break;
            }
            // A preconnect that never asked for anything: close it and go back
            // to waiting for a real request, rather than answering a question
            // nobody put.
            if (total == 0) continue;

            var head_buf: [160]u8 = undefined;
            const head = std.fmt.bufPrint(
                &head_buf,
                "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n" ++
                    "Content-Length: {d}\r\nConnection: close\r\n\r\n",
                .{html.len},
            ) catch return;
            socket_rw.writeAllStream(conn.stream, head) catch continue;
            socket_rw.writeAllStream(conn.stream, html) catch continue;
            // `Connection: close` means the client waits for a FIN, so send one
            // explicitly rather than leaving it to the close above.
            _ = std.os.windows.ws2_32.shutdown(
                conn.stream.handle,
                std.os.windows.ws2_32.SD_SEND,
            );
        }
    }
};

/// A loopback HTTP server whose page CHANGES on every request, for the
/// `+reload` test (T390).
///
/// The page reports the request number it was built from, so the pane's
/// `active_heading` says which fetch the document in front of the user came
/// from. That is the only way to tell a real re-fetch from a reload the
/// browser answered out of its cache — the two are pixel-identical from
/// outside, which is exactly why P8 pins the DevTools call.
///
/// The response is deliberately CACHEABLE (`max-age=600`): with a fresh cache
/// entry available, a cache-allowed reload is entitled to skip the network
/// entirely, so a stale answer here is a genuine possibility rather than a
/// hypothetical.
const ReloadPage = struct {
    /// The one path this server answers, lowercase because the request line is
    /// matched against a lowercased copy.
    const path = "/t390.html";

    server: std.net.Server,
    port: u16,
    thread: std.Thread,
    /// Requests served so far. Written by the serving thread, read by the
    /// test — atomically, because they are different threads.
    requests: std.atomic.Value(u32) = .init(0),
    /// Whether the LAST request asked for a cache bypass. Chromium sends
    /// `Cache-Control: no-cache` for a hard reload and `max-age=0` for a
    /// normal one, so this is the request-side proof that `ignoreCache`
    /// reached the wire.
    no_cache: std.atomic.Value(bool) = .init(false),
    /// See `TestPage.stopping` — same reason, same shutdown handshake.
    stopping: std.atomic.Value(bool) = .init(false),

    fn start(self: *ReloadPage) !void {
        const addr = try std.net.Address.parseIp("127.0.0.1", 0);
        self.server = try addr.listen(.{ .reuse_address = true });
        errdefer self.server.deinit();
        self.port = self.server.listen_address.getPort();
        self.requests = .init(0);
        self.no_cache = .init(false);
        self.stopping = .init(false);
        self.thread = try std.Thread.spawn(thread_stack.config, serve, .{self});
    }

    /// Wake the accept with a real connection before closing the listener — see
    /// `TestPage.stop` (T430).
    fn stop(self: *ReloadPage) void {
        self.stopping.store(true, .monotonic);
        if (std.net.tcpConnectToAddress(self.server.listen_address)) |s| s.close() else |_| {}
        self.thread.join();
        self.server.deinit();
    }

    fn serve(self: *ReloadPage) void {
        while (true) {
            const conn = self.server.accept() catch return;
            defer conn.stream.close();
            if (self.stopping.load(.monotonic)) return;
            setRecvTimeout(conn.stream.handle, 2000);

            var buf: [4096]u8 = undefined;
            var total: usize = 0;
            while (total < buf.len) {
                const n = socket_rw.readStream(conn.stream, buf[total..]) catch break;
                if (n == 0) break;
                total += n;
                if (std.mem.indexOf(u8, buf[0..total], "\r\n\r\n") != null) break;
            }
            // A preconnect that never asked for anything — see `TestPage.serve`.
            if (total == 0) continue;
            // ASCII-insensitive: header VALUES are not case-normalized by
            // anyone, and matching only the lowercase spelling would make the
            // oracle depend on Chromium's capitalization.
            var lower_buf: [4096]u8 = undefined;
            const lower = std.ascii.lowerString(lower_buf[0..total], buf[0..total]);

            // Only the PAGE counts. Chromium asks every origin it visits for a
            // `/favicon.ico` that was never offered, so a server that counted
            // every request reported four fetches for two loads — and served
            // the favicon request an HTML body carrying the next number, which
            // put the page one ahead of the truth. Counting the document alone
            // is what makes "requests == 2" mean "loaded twice".
            if (std.mem.indexOf(u8, lower, "get " ++ path ++ " ") == null) {
                socket_rw.writeAllStream(
                    conn.stream,
                    "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                ) catch {};
                _ = std.os.windows.ws2_32.shutdown(
                    conn.stream.handle,
                    std.os.windows.ws2_32.SD_SEND,
                );
                continue;
            }

            self.no_cache.store(
                std.mem.indexOf(u8, lower, "no-cache") != null,
                .release,
            );
            const n = self.requests.fetchAdd(1, .acq_rel) + 1;

            var body_buf: [512]u8 = undefined;
            const body = std.fmt.bufPrint(&body_buf,
                \\<!doctype html><meta charset="utf-8"><title>t390</title>
                \\<p>request {d}</p>
                \\<script>
                \\(function () {{
                \\  var w = window.webkit && window.webkit.messageHandlers
                \\    && window.webkit.messageHandlers.viewerTOC;
                \\  if (!w) return;
                \\  w.postMessage({{ type: "active", id: "req{d}" }});
                \\}})();
                \\</script>
                \\
            , .{ n, n }) catch continue;

            var head_buf: [220]u8 = undefined;
            const head = std.fmt.bufPrint(
                &head_buf,
                "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n" ++
                    "Cache-Control: max-age=600\r\n" ++
                    "Content-Length: {d}\r\nConnection: close\r\n\r\n",
                .{body.len},
            ) catch continue;
            socket_rw.writeAllStream(conn.stream, head) catch continue;
            socket_rw.writeAllStream(conn.stream, body) catch continue;
            _ = std.os.windows.ws2_32.shutdown(
                conn.stream.handle,
                std.os.windows.ws2_32.SD_SEND,
            );
        }
    }
};

test "T1990: a website's card is the colour the page reports, not an assumed white" {
    const alloc = testing.allocator;
    var pane: ViewerPane = .{ .state = .ready, .mode = .web };
    defer pane.deinit(alloc);
    const white: color_math.Rgb = .{ .r = 0xFF, .g = 0xFF, .b = 0xFF };

    // Before the page has said anything, the browser's default.
    try testing.expectEqual(white, pane.cardColors().fill);

    const apply = struct {
        fn run(a: Allocator, p: *ViewerPane, json: []const u8) void {
            const parsed = bridge.parse(a, json).?;
            defer parsed.deinit();
            p.applyMessage(a, parsed.message);
        }
    }.run;

    // A dark dashboard: the card goes dark with it - the white ring is gone.
    apply(alloc, &pane, "{\"type\":\"pageBackground\",\"r\":13,\"g\":17,\"b\":23,\"a\":1}");
    try testing.expectEqual(color_math.Rgb{ .r = 13, .g = 17, .b = 23 }, pane.cardColors().fill);

    // A loose .html file is the same rule.
    pane.mode = .html;
    try testing.expectEqual(color_math.Rgb{ .r = 13, .g = 17, .b = 23 }, pane.cardColors().fill);

    // Half-transparent black over the browser's white.
    apply(alloc, &pane, "{\"type\":\"pageBackground\",\"r\":0,\"g\":0,\"b\":0,\"a\":0.5}");
    try testing.expectEqual(color_math.Rgb{ .r = 128, .g = 128, .b = 128 }, pane.cardColors().fill);

    // A page that sets no colour shows the browser's white again.
    apply(alloc, &pane, "{\"type\":\"pageBackground\"}");
    try testing.expectEqual(white, pane.cardColors().fill);
}

test "page messages land on the pane, in the pane's own memory" {
    // The bridge's native half without a browser: what `onWebMessageReceived`
    // does once the JSON is parsed. The oracle that matters is OWNERSHIP — the
    // parse arena is freed the moment the COM callback returns, so a pane that
    // kept the arena's slices would be reading freed memory on the next repaint.
    const alloc = testing.allocator;
    var pane: ViewerPane = .{};
    defer pane.deinit(alloc);

    {
        const parsed = bridge.parse(alloc,
            \\{"type":"headings","items":[
            \\  {"id":"one","text":"One","level":1},
            \\  {"id":"two","text":"Two","level":2}]}
        ).?;
        pane.applyMessage(alloc, parsed.message);
        // Freed HERE, before a single assertion: the pane's copies have to
        // stand on their own from this line on.
        parsed.deinit();
    }
    try testing.expectEqual(@as(usize, 2), pane.headings.len);
    try testing.expectEqualStrings("one", pane.headings[0].id);
    try testing.expectEqualStrings("One", pane.headings[0].text);
    try testing.expectEqual(@as(u8, 1), pane.headings[0].level);
    try testing.expectEqualStrings("two", pane.headings[1].id);
    try testing.expectEqual(@as(u8, 2), pane.headings[1].level);

    {
        const parsed = bridge.parse(alloc, "{\"type\":\"active\",\"id\":\"two\"}").?;
        pane.applyMessage(alloc, parsed.message);
        parsed.deinit();
    }
    try testing.expectEqualStrings("two", pane.active_heading.?);

    // A second document replaces the first outright rather than appending, and
    // the testing allocator is the oracle for the old list being freed.
    {
        const parsed = bridge.parse(alloc, "{\"type\":\"headings\",\"items\":[{\"id\":\"x\",\"text\":\"X\",\"level\":1}]}").?;
        pane.applyMessage(alloc, parsed.message);
        parsed.deinit();
    }
    try testing.expectEqual(@as(usize, 1), pane.headings.len);
    try testing.expectEqualStrings("x", pane.headings[0].id);
    // Replacing the headings clears the active id with them: it named a heading
    // in a document that is gone.
    try testing.expectEqual(@as(?[]u8, null), pane.active_heading);

    // An empty list is a real message (the page cleared its document), and it
    // has to empty the pane rather than be ignored.
    {
        const parsed = bridge.parse(alloc, "{\"type\":\"headings\",\"items\":[]}").?;
        pane.applyMessage(alloc, parsed.message);
        parsed.deinit();
    }
    try testing.expectEqual(@as(usize, 0), pane.headings.len);

    // A quote is ignored outright (T3962): Mac 51905d81f removed the Quote
    // toolbar and the composer it filed into, so nothing in the pane moves.
    {
        const parsed = bridge.parse(alloc, "{\"type\":\"quote\",\"text\":\"hello\"}").?;
        pane.applyMessage(alloc, parsed.message);
        parsed.deinit();
    }
    try testing.expectEqual(@as(usize, 0), pane.headings.len);
}

test "a page message that arrives after the pane is gone is dropped" {
    // Same hazard as the new-window handler: the runtime can invoke an event
    // handler after the pane it was registered for has been closed. The token
    // is what makes that survivable, and the testing allocator is the oracle.
    const alloc = testing.allocator;
    const p = try alloc.create(Pending);
    var pane: ViewerPane = .{};
    p.* = .{ .pane = &pane, .refs = 2, .alloc = alloc };
    pane.pending = p;

    pane.deinit(alloc);
    try testing.expectEqual(@as(?*ViewerPane, null), p.pane);
    // No args object either, which is the other null this path has to tolerate.
    try testing.expectEqual(com.S_OK, onWebMessageReceived(p, null, null));
    p.release();
}

test "T1170: waitFor's deadline is stillness, not wall clock" {
    // The bound this test defends: a wait must fail a WEDGED pane as fast as
    // the old wall-clock one did, and must NOT fail a pane that is plainly
    // still moving. Those are the two halves the agent lane got wrong — 5000+
    // tests and a live WebView2 beside it meant 30s of clock was not 30s of
    // progress, and the lane went red for load rather than for a defect.
    var msg: w32.MSG = undefined;

    // A pane nothing touches is still from the first tick, so a 1s bound
    // gives up in about a second — nowhere near the 8s ceiling.
    {
        var pane: ViewerPane = .{};
        var timer = try std.time.Timer.start();
        try testing.expectError(error.WaitForTimeout, waitFor(&msg, 1, struct {
            fn ready(_: *ViewerPane) bool {
                return false;
            }
        }.ready, &pane));
        const ms = timer.read() / std.time.ns_per_ms;
        try testing.expect(ms >= 900);
        try testing.expect(ms < 5_000);
    }

    // A pane that keeps changing keeps its wait alive PAST the bound: this one
    // needs ~2.5s of wall clock against a 1s bound, which is exactly the case
    // the old code failed.
    {
        var pane: ViewerPane = .{};
        const Changing = struct {
            var ticks: u32 = 0;
            fn ready(p: *ViewerPane) bool {
                ticks += 1;
                // Any observable change resets the stall clock; zoom is the
                // cheapest one to move.
                p.zoom_factor += 1.0;
                return ticks > 250;
            }
        };
        Changing.ticks = 0;
        var timer = try std.time.Timer.start();
        try waitFor(&msg, 1, Changing.ready, &pane);
        try testing.expect(timer.read() / std.time.ns_per_ms > 1_000);
    }

    // ...but not forever. A pane that changes and changes and never satisfies
    // the predicate is a livelock, and the ceiling (8x the bound) is what
    // stops the stall clock from being reset indefinitely.
    {
        var pane: ViewerPane = .{};
        var timer = try std.time.Timer.start();
        try testing.expectError(error.WaitForTimeout, waitFor(&msg, 1, struct {
            fn ready(p: *ViewerPane) bool {
                p.zoom_factor += 1.0;
                return false;
            }
        }.ready, &pane));
        const ms = timer.read() / std.time.ns_per_ms;
        try testing.expect(ms >= 7_500);
        try testing.expect(ms < 20_000);
    }
}

test "T1170: the wait signature moves for every value a predicate can read" {
    // The signature IS the progress detector, so a field a predicate waits on
    // that the signature cannot see would silently restore the old wall-clock
    // behavior for that wait.
    var pane: ViewerPane = .{};
    const base = waitSignature(&pane);

    pane.page_loaded = true;
    const after_load = waitSignature(&pane);
    try testing.expect(after_load != base);

    pane.diff_pushed = true;
    const after_push = waitSignature(&pane);
    try testing.expect(after_push != after_load);

    pane.state = .ready;
    const after_state = waitSignature(&pane);
    try testing.expect(after_state != after_push);

    // The callback counter is the one that carries a single-step wait. A
    // navigation moves nothing else on the pane until it completes, so without
    // this the stillness bound would collapse back to a wall-clock one for
    // exactly the wait that failed the lane on 2026-08-31.
    pane.wait_progress += 1;
    try testing.expect(waitSignature(&pane) != after_state);

    // And the diff probe's two round trips, which is the wait that started
    // this: an empty probe already reads differently from no probe at all, so
    // the listing landing and the patch landing both move the signature.
    var probe = ViewerDiffProbe.init(testing.allocator);
    defer probe.deinit();
    const without_probe = waitSignature(&pane);
    pane.diff_probe = probe;
    try testing.expect(waitSignature(&pane) != without_probe);
    pane.diff_probe = null;
}

test "visibility is recorded even before a controller exists" {
    // A pane hidden while its controller is still coming up must come up
    // hidden — `adoptController` replays `visible`, and the pane is the one
    // holding that truth.
    var pane: ViewerPane = .{};
    try testing.expect(pane.visible);
    pane.setVisible(false);
    try testing.expect(!pane.visible);
    pane.setVisible(true);
    try testing.expect(pane.visible);

    // Same for focus: the WM_SETFOCUS that arrives before the controller must
    // not be lost.
    try testing.expect(!pane.focused);
    pane.focus();
    try testing.expect(pane.focused);
}

test "T3036: a deferred start is paid on the first show, once, and never while hidden" {
    // The bookkeeping half of `startWhenShown`, without a window: a hidden
    // pane keeps its start owed, the first show pays it, and nothing pays it
    // twice. (No host window here, so paying it clears the debt without
    // reaching `start` - the live chain is the acceptance's to prove.)
    var host: webview2.Host = undefined;
    var pane: ViewerPane = .{};
    pane.deferred_start = .{ .alloc = testing.allocator, .host = &host };

    pane.setVisible(false);
    try testing.expect(pane.startDeferred());
    pane.setVisible(false); // no change: still owed
    try testing.expect(pane.startDeferred());

    pane.setVisible(true);
    try testing.expect(!pane.startDeferred());
    try testing.expectEqual(State.idle, pane.state);

    // A pane that already started (or failed) is never started again by a
    // late show: the debt is dropped, not paid.
    var started: ViewerPane = .{ .state = .failed };
    started.deferred_start = .{ .alloc = testing.allocator, .host = &host };
    started.setVisible(false);
    started.setVisible(true);
    try testing.expect(!started.startDeferred());
    try testing.expectEqual(State.failed, started.state);
}

test "T1185: the bar's band is reserved in every viewer mode" {
    // No window and no browser: `contentTop` is where the pane decides how
    // much of itself the page gets, and since T1185 that answer no longer
    // depends on a hover poll, a pin, or which mode the pane is in — a
    // markdown document reserves exactly the band a website does.
    var pane: ViewerPane = .{};

    // With no bar (the degraded path where the chrome could not be created),
    // the page gets the whole pane and nothing is reserved for a bar that is
    // not there.
    for ([_]content.Mode{ .web, .html, .markdown, .code, .diff }) |m| {
        pane.mode = m;
        try testing.expectEqual(@as(i32, 0), pane.contentTop(640));
    }

    // With a bar, every mode reserves the same band — the layout's own
    // `bar_h`, so the reserve and the paint read one source.
    // Only the two fields `shown()` reads are set: the test needs a bar to
    // exist, not a window to exist behind it.
    var nav: ViewerNavBar = undefined;
    nav.show_contents = false;
    nav.diff_mode = false;
    nav.reveal_file_len = 0;
    pane.nav = &nav;
    defer pane.nav = null;
    const band = nav_layout.Layout.init(pane.scale, 640, .{}).bar_h;
    try testing.expect(band > 0);
    for ([_]content.Mode{ .web, .html, .markdown, .code, .diff }) |m| {
        pane.mode = m;
        try testing.expectEqual(band, pane.contentTop(640));
    }
}

test "T1802: the Reveal button follows the pane to a local file, and only there" {
    // No window and no browser: what the bar is told is `revealFile`, and it
    // must track the pane's CURRENT location across every kind of navigation.
    const alloc = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_][]const u8{ "a.md", "b.zig", "c.html", "d.png" }) |name| {
        try tmp.dir.writeFile(.{ .sub_path = name, .data = "x" });
    }
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try tmp.dir.realpath(".", &root_buf);

    var pane: ViewerPane = .{};
    defer pane.deinit(alloc);
    // Markdown, code, an HTML page and an image are all local files.
    for ([_][]const u8{ "a.md", "b.zig", "c.html", "d.png" }) |name| {
        const path = try std.fs.path.join(alloc, &.{ root, name });
        defer alloc.free(path);
        try pane.navigate(alloc, path);
        try testing.expect(pane.mode.isFile());
        try testing.expectEqualStrings(path, pane.revealFile().?);
    }
    // A website and a diff have no single file to reveal.
    try pane.navigate(alloc, "https://example.com/");
    try testing.expect(pane.revealFile() == null);
    try pane.navigate(alloc, "git-status:");
    try testing.expectEqual(content.Mode.diff, pane.mode);
    try testing.expect(pane.revealFile() == null);
}

test "a restored open re-homes the pane; a fresh open homes it where it went" {
    // The T90h round-trip, with no browser in it: a pane restored at the place
    // it had NAVIGATED to must keep the home it was OPENED with, or the Home
    // button quietly starts meaning "wherever you last were".
    const alloc = testing.allocator;

    var restored: ViewerPane = .{};
    defer restored.deinit(alloc);
    const open: Open = .{
        .location = "https://example.com/",
        .home_location = "D:\\git\\ghoztty\\README.md",
        .origin_directory = "D:\\git\\ghoztty",
    };
    try restored.navigate(alloc, open.location);
    // Navigation seeds home from the location — the fresh-open behavior — and
    // the override has to land ON TOP of it, which is the whole reason
    // `applyOpenMetadata` runs after `navigate` and not before.
    try testing.expectEqualStrings("https://example.com/", restored.home_location.?);
    restored.applyOpenMetadata(alloc, open);
    try testing.expectEqualStrings("https://example.com/", restored.location.?);
    try testing.expectEqualStrings("D:\\git\\ghoztty\\README.md", restored.home_location.?);
    try testing.expectEqualStrings("D:\\git\\ghoztty", restored.origin_directory.?);

    // A FRESH open says nothing about home or origin, so navigation's own seed
    // stands and the pane records no origin at all.
    var fresh: ViewerPane = .{};
    defer fresh.deinit(alloc);
    const plain: Open = .{ .location = "about:blank" };
    try fresh.navigate(alloc, plain.location);
    fresh.applyOpenMetadata(alloc, plain);
    try testing.expectEqualStrings("about:blank", fresh.home_location.?);
    try testing.expect(fresh.origin_directory == null);

    // And a later navigation still moves only `location`: the override is not a
    // new rule, it is the same one restore has to be able to state explicitly.
    try fresh.navigate(alloc, "https://example.org/");
    try testing.expectEqualStrings("https://example.org/", fresh.location.?);
    try testing.expectEqualStrings("about:blank", fresh.home_location.?);
}

var t3218_parked: ?f32 = null;
fn t3218ParkedScale(v: *ViewerPane) ?f32 {
    _ = v;
    return t3218_parked;
}

test "T3218: a viewer in a parked workspace takes the workspace's scale, not its host's DPI" {
    // The host-window floor alone, no WebView2: the scale is decided before a
    // controller exists, at host creation and on every bounds sync.
    const alloc = testing.allocator;
    const hinstance = w32.GetModuleHandleW(null);
    _ = registerClass(hinstance);
    defer _ = w32.UnregisterClassW(CLASS_NAME, hinstance);

    const parent_class = std.unicode.utf8ToUtf16LeStringLiteral("GhozttyT3218TestParent");
    const pc = w32.WNDCLASSEXW{
        .cbSize = @sizeOf(w32.WNDCLASSEXW),
        .style = 0,
        .lpfnWndProc = &w32.DefWindowProcW,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = hinstance,
        .hIcon = null,
        .hCursor = null,
        .hbrBackground = null,
        .lpszMenuName = null,
        .lpszClassName = parent_class,
        .hIconSm = null,
    };
    _ = w32.RegisterClassExW(&pc);
    defer _ = w32.UnregisterClassW(parent_class, hinstance);

    // Stands in for the park host: a hidden popup on the primary monitor.
    const parent = w32.CreateWindowExW(
        0,
        parent_class,
        std.unicode.utf8ToUtf16LeStringLiteral("park host"),
        w32.WS_POPUP,
        0,
        0,
        1,
        1,
        null,
        null,
        hinstance,
        null,
    ) orelse return error.Win32Error;
    defer _ = w32.DestroyWindow(parent);
    const host_dpi = w32.GetDpiForWindow(parent);
    try testing.expect(host_dpi != 0);
    const host_scale = @as(f32, @floatFromInt(host_dpi)) / 96.0;
    // The shared window sits on a monitor of another scale.
    const workspace_scale = host_scale + 0.5;

    var pane: ViewerPane = .{};
    defer pane.deinit(alloc);
    pane.parked_scale = &t3218ParkedScale;
    t3218_parked = workspace_scale;
    defer t3218_parked = null;

    // Born parked: the workspace's scale, not the park host's DPI.
    try pane.createHostWindow(hinstance, parent, .{ .left = 0, .top = 0, .right = 300, .bottom = 200 });
    try testing.expectEqual(workspace_scale, pane.scale);
    // A bounds sync while still parked must not snap it back.
    pane.syncBounds();
    try testing.expectEqual(workspace_scale, pane.scale);

    // Shown (the workspace has a window again): the host's own DPI rules.
    t3218_parked = null;
    pane.readScale();
    try testing.expectEqual(host_scale, pane.scale);

    // Moved back into a parked workspace (adoptPane's re-read).
    t3218_parked = workspace_scale;
    pane.readScale();
    try testing.expectEqual(workspace_scale, pane.scale);
}

test "T380: the dim overlay glues to the host window and follows it" {
    // The viewer half of T74, proven on the host floor alone — no WebView2.
    // The overlay is a property of the HOST window (T373), so a pane whose
    // controller never arrived still dims correctly; the composited look on a
    // real split is the acceptance script's oracle, not this one's.
    const alloc = testing.allocator;
    const hinstance = w32.GetModuleHandleW(null);
    _ = registerClass(hinstance);
    defer _ = w32.UnregisterClassW(CLASS_NAME, hinstance);

    const parent_class = std.unicode.utf8ToUtf16LeStringLiteral("GhozttyDimTestParent");
    const pc = w32.WNDCLASSEXW{
        .cbSize = @sizeOf(w32.WNDCLASSEXW),
        .style = 0,
        .lpfnWndProc = &w32.DefWindowProcW,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = hinstance,
        .hIcon = null,
        .hCursor = null,
        .hbrBackground = null,
        .lpszMenuName = null,
        .lpszClassName = parent_class,
        .hIconSm = null,
    };
    _ = w32.RegisterClassExW(&pc);
    defer _ = w32.UnregisterClassW(parent_class, hinstance);

    const parent = w32.CreateWindowExW(
        0,
        parent_class,
        std.unicode.utf8ToUtf16LeStringLiteral("dim test"),
        w32.WS_OVERLAPPEDWINDOW,
        0,
        0,
        800,
        600,
        null,
        null,
        hinstance,
        null,
    ) orelse return error.Win32Error;
    defer _ = w32.DestroyWindow(parent);

    var pane: ViewerPane = .{};
    defer pane.deinit(alloc);

    // No host window yet: the call must be a safe no-op, the way every other
    // pre-createHostWindow entry point is.
    pane.showDimOverlay(alloc, w32.RGB(16, 16, 20), 77, null);
    try testing.expect(pane.dim_overlay == null);

    try pane.createHostWindow(hinstance, parent, .{ .left = 0, .top = 0, .right = 300, .bottom = 200 });
    const host = pane.hwnd.?;

    pane.showDimOverlay(alloc, w32.RGB(16, 16, 20), 77, null);
    const d = pane.dim_overlay orelse return error.NoOverlay;
    try testing.expect(shownByStyle(d.hwnd));

    // Click-through, non-activating, DWM-composited — the T74 contract, and
    // the reason a dimmed viewer still takes the click that focuses it.
    const ex: u32 = @bitCast(w32.GetWindowLongW(d.hwnd, w32.GWL_EXSTYLE));
    try testing.expect(ex & w32.WS_EX_LAYERED != 0);
    try testing.expect(ex & w32.WS_EX_TRANSPARENT != 0);
    try testing.expect(ex & w32.WS_EX_NOACTIVATE != 0);

    // Glued to the host: same screen rect.
    var host_rect: w32.RECT = undefined;
    var overlay_rect: w32.RECT = undefined;
    try testing.expect(w32.GetWindowRect(host, &host_rect) != 0);
    try testing.expect(w32.GetWindowRect(d.hwnd, &overlay_rect) != 0);
    try testing.expectEqual(host_rect, overlay_rect);

    // A divider drag moves the host; the next update call must re-glue.
    _ = w32.MoveWindow(host, 40, 30, 150, 100, 0);
    pane.showDimOverlay(alloc, w32.RGB(16, 16, 20), 77, null);
    try testing.expect(w32.GetWindowRect(host, &host_rect) != 0);
    try testing.expect(w32.GetWindowRect(d.hwnd, &overlay_rect) != 0);
    try testing.expectEqual(host_rect, overlay_rect);

    // Focus back: the overlay hides but stays allocated for the next flip.
    pane.hideDimOverlay();
    try testing.expect(!shownByStyle(d.hwnd));
    try testing.expect(pane.dim_overlay != null);

    // The heal pass runs against a live overlay without complaint (T142).
    pane.healOverlayZOrders();
}

test "T3049: a hidden git-status: pane has no poll timer, and a failed one never gets one back" {
    // The oracle is the timer itself: `KillTimer` answers nonzero only when
    // there was one to kill, so each probe below also takes the timer away,
    // and each re-arm says how it came back. Host floor only - no WebView2.
    const alloc = testing.allocator;
    const hinstance = w32.GetModuleHandleW(null);
    _ = registerClass(hinstance);
    defer _ = w32.UnregisterClassW(CLASS_NAME, hinstance);

    const parent_class = std.unicode.utf8ToUtf16LeStringLiteral("GhozttyT3049Parent");
    const pc = w32.WNDCLASSEXW{
        .cbSize = @sizeOf(w32.WNDCLASSEXW),
        .style = 0,
        .lpfnWndProc = &w32.DefWindowProcW,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = hinstance,
        .hIcon = null,
        .hCursor = null,
        .hbrBackground = null,
        .lpszMenuName = null,
        .lpszClassName = parent_class,
        .hIconSm = null,
    };
    _ = w32.RegisterClassExW(&pc);
    defer _ = w32.UnregisterClassW(parent_class, hinstance);
    const parent = w32.CreateWindowExW(0, parent_class, std.unicode.utf8ToUtf16LeStringLiteral("t3049"), w32.WS_OVERLAPPEDWINDOW, 0, 0, 400, 300, null, null, hinstance, null) orelse return error.Win32Error;
    defer _ = w32.DestroyWindow(parent);

    var pane: ViewerPane = .{};
    defer pane.deinit(alloc);
    try pane.createHostWindow(hinstance, parent, .{ .left = 0, .top = 0, .right = 300, .bottom = 200 });
    const host = pane.hwnd.?;

    // Positive control: a shown `git-status:` pane polls.
    try pane.navigate(alloc, "git-status:");
    try testing.expect(w32.KillTimer(host, diff_timer_id) != 0);

    // Hidden: no timer at all, not a timer that skips (THE ORACLE - restoring
    // the T2913-only behavior leaves one armed here).
    pane.setVisible(true);
    pane.syncDiffPoll();
    pane.setVisible(false);
    try testing.expectEqual(@as(i32, 0), w32.KillTimer(host, diff_timer_id));

    // Shown again: the poll is back.
    pane.setVisible(true);
    try testing.expect(w32.KillTimer(host, diff_timer_id) != 0);

    // Navigating while hidden arms nothing; the show arms it.
    pane.setVisible(false);
    try pane.navigate(alloc, "git-status:");
    try testing.expectEqual(@as(i32, 0), w32.KillTimer(host, diff_timer_id));
    pane.setVisible(true);
    try testing.expect(w32.KillTimer(host, diff_timer_id) != 0);

    // A fixed range never polls, shown or not.
    try pane.navigate(alloc, "git-diff:HEAD~1..HEAD");
    try testing.expectEqual(@as(i32, 0), w32.KillTimer(host, diff_timer_id));

    // PA-V30: a pane that gave up on its page stops polling, and a later
    // show does not start it again.
    try pane.navigate(alloc, "git-status:");
    pane.fail(.browser_process_exited);
    try testing.expectEqual(@as(i32, 0), w32.KillTimer(host, diff_timer_id));
    pane.setVisible(false);
    pane.setVisible(true);
    try testing.expectEqual(@as(i32, 0), w32.KillTimer(host, diff_timer_id));
}

// T1295: the same overlay, asked the same question twice. A viewer pane over
// Remote Desktop kept getting darker the longer it sat there, and the only
// lever the app has over a layered blend that is not idempotent is to stop
// asking for one it does not need. `show()` reports whether it touched the
// window, so "did this re-blend?" is answerable without a screen.
test "T1295: a redundant dim-overlay show does not re-blend" {
    // A viewer pane over Remote Desktop kept getting darker the longer it sat
    // there. The app's alpha bookkeeping cannot accumulate (one overlay per
    // pane, alpha applied only when it changes), so the only lever it has
    // over a layered blend that is NOT idempotent is to stop asking for one
    // it does not need: `show()` rides every layout, focus, move, activate
    // and config event and used to SetWindowPos(SWP_SHOWWINDOW) every time.
    // It now reports whether it touched the window, which is how "did this
    // re-blend?" is answerable without a composited screen.
    const alloc = testing.allocator;
    const hinstance = w32.GetModuleHandleW(null);
    _ = registerClass(hinstance);
    defer _ = w32.UnregisterClassW(CLASS_NAME, hinstance);

    const parent_class = std.unicode.utf8ToUtf16LeStringLiteral("GhozttyDimReblendTestParent");
    const pc = w32.WNDCLASSEXW{
        .cbSize = @sizeOf(w32.WNDCLASSEXW),
        .style = 0,
        .lpfnWndProc = &w32.DefWindowProcW,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = hinstance,
        .hIcon = null,
        .hCursor = null,
        .hbrBackground = null,
        .lpszMenuName = null,
        .lpszClassName = parent_class,
        .hIconSm = null,
    };
    _ = w32.RegisterClassExW(&pc);
    defer _ = w32.UnregisterClassW(parent_class, hinstance);

    const parent = w32.CreateWindowExW(
        0,
        parent_class,
        std.unicode.utf8ToUtf16LeStringLiteral("dim reblend test"),
        w32.WS_OVERLAPPEDWINDOW,
        0,
        0,
        800,
        600,
        null,
        null,
        hinstance,
        null,
    ) orelse return error.Win32Error;
    defer _ = w32.DestroyWindow(parent);

    var pane: ViewerPane = .{};
    defer pane.deinit(alloc);
    try pane.createHostWindow(hinstance, parent, .{ .left = 0, .top = 0, .right = 300, .bottom = 200 });
    const host = pane.hwnd.?;

    pane.showDimOverlay(alloc, w32.RGB(16, 16, 20), 77, null);
    const d = pane.dim_overlay orelse return error.NoOverlay;
    try testing.expect(d.shown);

    // Every steady-state event - a focus change elsewhere, a WM_MOVE that did
    // not move this pane, a config reload that changed nothing - lands here
    // with identical arguments and must do nothing at all.
    try testing.expect(!d.show(w32.RGB(16, 16, 20), 77, null));
    try testing.expect(!d.show(w32.RGB(16, 16, 20), 77, null));
    try testing.expect(!d.show(w32.RGB(16, 16, 20), 77, null));

    // A real change still gets through: the pane moves...
    _ = w32.MoveWindow(host, 40, 30, 150, 100, 0);
    try testing.expect(d.show(w32.RGB(16, 16, 20), 77, null));
    try testing.expect(!d.show(w32.RGB(16, 16, 20), 77, null));

    // ...unfocused-split-opacity changes...
    try testing.expect(d.show(w32.RGB(16, 16, 20), 128, null));
    try testing.expect(!d.show(w32.RGB(16, 16, 20), 128, null));

    // ...unfocused-split-fill changes...
    try testing.expect(d.show(w32.RGB(32, 0, 0), 128, null));
    try testing.expect(!d.show(w32.RGB(32, 0, 0), 128, null));

    // ...and a hide/show flip (focus out and back) always replaces it.
    d.hide();
    try testing.expect(!d.shown);
    try testing.expect(d.show(w32.RGB(32, 0, 0), 128, null));
}

// -------------------------------------------------------------------------
// T163: popup adoption, against the live runtime
// -------------------------------------------------------------------------

/// A loopback HTTP server whose one page opens a popup, for the T163 test.
///
/// The opener does its `window.open()` from `onload` and keeps the returned
/// handle on `window.__w`, which is what makes the whole thing checkable: a
/// popup that was really ADOPTED is the window that handle names, so writing
/// through it lands in our pane and `__w.close()` closes it. A popup we merely
/// re-navigated to the same location would be a different window, and both
/// would be silent no-ops.
const PopupPage = struct {
    /// Non-square on purpose: `ICoreWebView2WindowFeatures` puts `Height`
    /// before `Width` in its vtable, and a square request could not tell a
    /// swapped pair from a correct one.
    const want_w = 520;
    const want_h = 680;
    /// What the opener writes into the adopted popup, read back off the popup
    /// pane's title (which arrives over `DocumentTitleChanged`).
    const popup_title = "t163-adopted";

    const html = std.fmt.comptimePrint(
        \\<!doctype html><meta charset="utf-8"><title>t163-opener</title>
        \\<body>opener
        \\<script>
        \\window.addEventListener("load", function () {{
        \\  window.__w = window.open("", "t163", "width={d},height={d}");
        \\  if (window.__w) {{
        \\    window.__w.document.write(
        \\      "<!doctype html><title>{s}</title><body>popup");
        \\    window.__w.document.close();
        \\  }}
        \\}});
        \\</script>
        \\
    , .{ want_w, want_h, popup_title });

    server: std.net.Server,
    port: u16,
    thread: std.Thread,
    stopping: std.atomic.Value(bool) = .init(false),

    fn start(self: *PopupPage) !void {
        const addr = try std.net.Address.parseIp("127.0.0.1", 0);
        self.server = try addr.listen(.{ .reuse_address = true });
        errdefer self.server.deinit();
        self.port = self.server.listen_address.getPort();
        self.stopping = .init(false);
        self.thread = try std.Thread.spawn(thread_stack.config, serve, .{self});
    }

    /// Wake the accept, then close — `TestPage.stop`'s rule, same reason (T430).
    fn stop(self: *PopupPage) void {
        self.stopping.store(true, .monotonic);
        if (std.net.tcpConnectToAddress(self.server.listen_address)) |s| s.close() else |_| {}
        self.thread.join();
        self.server.deinit();
    }

    fn serve(self: *PopupPage) void {
        while (true) {
            const conn = self.server.accept() catch return;
            defer conn.stream.close();
            if (self.stopping.load(.monotonic)) return;
            setRecvTimeout(conn.stream.handle, 2000);

            var buf: [4096]u8 = undefined;
            var total: usize = 0;
            while (total < buf.len) {
                const n = socket_rw.readStream(conn.stream, buf[total..]) catch break;
                if (n == 0) break;
                total += n;
                if (std.mem.indexOf(u8, buf[0..total], "\r\n\r\n") != null) break;
            }
            // A Chromium preconnect that asked nothing; see `TestPage.serve`.
            if (total == 0) continue;

            var head_buf: [160]u8 = undefined;
            const head = std.fmt.bufPrint(
                &head_buf,
                "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n" ++
                    "Content-Length: {d}\r\nConnection: close\r\n\r\n",
                .{html.len},
            ) catch return;
            socket_rw.writeAllStream(conn.stream, head) catch continue;
            socket_rw.writeAllStream(conn.stream, html) catch continue;
            _ = std.os.windows.ws2_32.shutdown(
                conn.stream.handle,
                std.os.windows.ws2_32.SD_SEND,
            );
        }
    }
};

/// Test seam for the popup trampoline (the live T163 test only). It stands in
/// for `Window.openPopupWindowFromViewer` under the same contract — take a
/// reference on the request, build a pane that carries it, and let that pane
/// answer the runtime — without an `App` or a split tree to build a real
/// window in.
const PopupSink = struct {
    alloc: Allocator,
    hinstance: ?w32.HINSTANCE,
    parent: w32.HWND,
    host: *webview2.Host,

    /// How many popups the trampoline was asked to open, and what the last one
    /// asked for.
    seen: u32 = 0,
    size: ?PopupSize = null,
    location_buf: [256]u8 = undefined,
    location_len: usize = 0,

    /// Every adopted pane, in the order they were adopted. Deliberately WITHOUT
    /// a `pane_view` on any of them: a leaf implies a live `parent_window` (that
    /// is what `notifyTitle` dereferences), and these panes have none. Both
    /// seams the popup path uses are keyed on the pane for exactly this reason.
    ///
    /// A LIST, not a single slot, because the single slot leaked: an unexpected
    /// second adoption overwrote the first pane's pointer and the test's own
    /// harness became the leak the lane reported (T860). A run that adopts twice
    /// must fail on the routing, not on the allocator.
    panes: [max_panes]?*ViewerPane = @splat(null),

    /// Whether the pane's close seam ran — the observable end of
    /// `window.close()`.
    closed: bool = false,

    /// More than this many adoptions is a runaway, not a test: the extras are
    /// freed on the spot so the sink cannot grow without bound.
    const max_panes = 4;

    fn location(self: *const PopupSink) []const u8 {
        return self.location_buf[0..self.location_len];
    }

    /// The FIRST adopted pane — the one every assertion in the test is about.
    fn pane(self: *const PopupSink) ?*ViewerPane {
        return self.panes[0];
    }

    /// Take ownership of a newly adopted pane. Returns false when there is no
    /// room, in which case the caller frees it.
    fn adopt(self: *PopupSink, p: *ViewerPane) bool {
        for (&self.panes) |*slot| {
            if (slot.* != null) continue;
            slot.* = p;
            return true;
        }
        return false;
    }

    fn deinit(self: *PopupSink) void {
        for (&self.panes) |*slot| {
            const p = slot.* orelse continue;
            p.deinit(self.alloc);
            self.alloc.destroy(p);
            slot.* = null;
        }
    }
};
var popup_sink: ?*PopupSink = null;

fn testPopupOpen(v: *ViewerPane, open: PopupOpen) void {
    _ = v;
    const sink = popup_sink orelse return;
    sink.seen += 1;
    sink.size = open.size;
    sink.location_len = @min(open.location.len, sink.location_buf.len);
    @memcpy(sink.location_buf[0..sink.location_len], open.location[0..sink.location_len]);
    // Named, every time. An adoption the test did not expect is the failure
    // itself, and its LOCATION is what says which popup was misrouted — without
    // it a second adoption reads as a leak thirty seconds later (T860).
    log.warn("T163: popup adoption #{d} at '{s}'", .{ sink.seen, open.location });

    // Everything below mirrors `Window.createViewerPane`, in the same order and
    // for the same reasons — most of all the retain before anything fallible.
    const viewer = sink.alloc.create(ViewerPane) catch return;
    viewer.* = .{};
    {
        var id_bytes: [16]u8 = undefined;
        std.crypto.random.bytes(&id_bytes);
        _ = pane_id_mod.format(&viewer.pane_id, id_bytes);
    }
    viewer.close_from_page = &testPopupClose;
    open.req.retain();
    viewer.popup = open.req;
    if (!sink.adopt(viewer)) {
        log.err("T163: more popups than the sink can hold; freeing this one", .{});
        viewer.deinit(sink.alloc);
        sink.alloc.destroy(viewer);
        return;
    }

    viewer.createHostWindow(
        sink.hinstance,
        sink.parent,
        .{ .left = 0, .top = 0, .right = 400, .bottom = 300 },
    ) catch return;
    viewer.navigate(sink.alloc, open.location) catch {};
    viewer.start(sink.alloc, sink.host);
}

fn testPopupClose(v: *ViewerPane) void {
    _ = v;
    if (popup_sink) |s| s.closed = true;
}

fn popupWasSeen(p: *ViewerPane) bool {
    _ = p;
    const s = popup_sink orelse return false;
    return s.seen > 0;
}

fn popupSettled(p: *ViewerPane) bool {
    return p.state != .waiting_env and p.state != .creating;
}

fn popupWroteTitle(p: *ViewerPane) bool {
    const t = p.title orelse return false;
    return std.mem.eql(u8, t, PopupPage.popup_title);
}

fn popupWasClosed(p: *ViewerPane) bool {
    _ = p;
    const s = popup_sink orelse return false;
    return s.closed;
}

fn aLinkWasRouted(p: *ViewerPane) bool {
    _ = p;
    const s = link_sink orelse return false;
    return s.entries.items.len > 0;
}

test "T163: a popup is adopted as a pane, sized, and can close itself" {
    // The claim under test is an ABI handshake — `GetDeferral`,
    // `put_NewWindow`, `WindowFeatures`, `add_WindowCloseRequested` — so it can
    // only be made against the live runtime, exactly like the host floor above.
    // On a box with no runtime the pane lands in `.failed` and the test says so
    // loudly rather than passing empty (T372's rule).
    const alloc = testing.allocator;

    var test_profile = try webview2.TestProfile.begin(alloc);
    defer test_profile.end();

    _ = w32.CoInitializeEx(null, w32.COINIT_APARTMENTTHREADED);

    const hinstance = w32.GetModuleHandleW(null);
    _ = registerClass(hinstance);
    defer _ = w32.UnregisterClassW(CLASS_NAME, hinstance);

    const parent_class = std.unicode.utf8ToUtf16LeStringLiteral("GhozttyPopupTestParent");
    const pc = w32.WNDCLASSEXW{
        .cbSize = @sizeOf(w32.WNDCLASSEXW),
        .style = 0,
        .lpfnWndProc = &w32.DefWindowProcW,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = hinstance,
        .hIcon = null,
        .hCursor = null,
        .hbrBackground = null,
        .lpszMenuName = null,
        .lpszClassName = parent_class,
        .hIconSm = null,
    };
    _ = w32.RegisterClassExW(&pc);
    defer _ = w32.UnregisterClassW(parent_class, hinstance);

    const parent = w32.CreateWindowExW(
        0,
        parent_class,
        std.unicode.utf8ToUtf16LeStringLiteral("popup test"),
        w32.WS_OVERLAPPEDWINDOW,
        0,
        0,
        800,
        600,
        null,
        null,
        hinstance,
        null,
    ) orelse return error.Win32Error;
    defer _ = w32.DestroyWindow(parent);

    var host = webview2.Host.init(alloc);
    defer host.deinit();

    var sink: PopupSink = .{
        .alloc = alloc,
        .hinstance = hinstance,
        .parent = parent,
        .host = &host,
    };
    defer sink.deinit();
    popup_sink = &sink;
    defer popup_sink = null;
    first_popup_user_initiated = null;
    last_popup_user_initiated = null;
    defer first_popup_user_initiated = null;
    defer last_popup_user_initiated = null;

    // No Ctrl, stated rather than sampled. Production reads this key off
    // `GetAsyncKeyState`, which is the whole desktop's keyboard: before T860 a
    // Ctrl the user was holding in ANOTHER APP at the instant the http leg
    // below ran flipped that popup from "goes to the browser" to "becomes a
    // pane", and this test failed ~13% of the time under load — as a leak,
    // thirty seconds downstream of the routing it was really about. What Ctrl
    // does to the routing is decided in `viewer_popup`, and tested there with
    // both states reachable on purpose.
    mods_probe = &struct {
        fn f() LinkMods {
            return .{};
        }
    }.f;
    defer mods_probe = null;

    // The browser leg must never reach `ShellExecuteW` from a test lane: it
    // would open the user's real browser over a green run.
    var links: LinkSink = .{ .alloc = alloc };
    defer links.deinit();
    link_sink = &links;
    defer link_sink = null;

    var page: PopupPage = undefined;
    try page.start();
    defer page.stop();

    var url_buf: [64]u8 = undefined;
    const opener_url = try std.fmt.bufPrint(
        &url_buf,
        "http://127.0.0.1:{d}/opener.html",
        .{page.port},
    );

    var opener: ViewerPane = .{};
    defer opener.deinit(alloc);
    {
        var id_bytes: [16]u8 = undefined;
        std.crypto.random.bytes(&id_bytes);
        _ = pane_id_mod.format(&opener.pane_id, id_bytes);
    }
    // No `pane_view` on either pane in this test, on purpose: setting one makes
    // `notifyTitle` dereference `parent_window`, which a bare pane leaves
    // undefined. The popup seams are pane-keyed so this stays possible.
    opener.open_popup_window = &testPopupOpen;

    // Under a two-lane box load this went red as `WebView2ControllerTimeout`
    // while passing alone (T2155): the controller's cold start outran the plain
    // hang deadline. Both helpers say why.
    try settleLiveEnvironment(alloc, &host, "T163");

    try opener.createHostWindow(hinstance, parent, .{ .left = 0, .top = 0, .right = 640, .bottom = 480 });
    try opener.navigate(alloc, opener_url);
    try useSourceViewerAssets(&opener, alloc); // T4175: never the user's install
    opener.start(alloc, &host);

    var msg: w32.MSG = undefined;
    try settleLiveController(&opener, "T163");
    if (opener.state == .failed) {
        log.warn(
            "SKIPPED live popup test, no usable runtime: {s}",
            .{@tagName(opener.failure.?)},
        );
        return;
    }
    log.warn("T163: opener controller ready, scale={d}", .{opener.scale});

    // ------------------------------------------------------------------
    // The page's `window.open("", "t163", "width=…,height=…")` is adopted.
    // ------------------------------------------------------------------
    try waitFor(&msg, 30, popupWasSeen, &opener);
    try testing.expectEqual(@as(u32, 1), sink.seen);
    // A popup that named no URL is the blank page its script writes into —
    // Mac's nil-URL case, which WebView2 spells `about:blank`.
    try testing.expectEqualStrings(content.blank_page, sink.location());

    // The size the opener asked for, scaled to this monitor. Non-square, so a
    // swapped Height/Width pair in the WindowFeatures vtable shows up here and
    // nowhere else in the tree.
    const want = viewer_popup.requestedSize(
        true,
        PopupPage.want_w,
        PopupPage.want_h,
        opener.scale,
    ).?;
    try testing.expectEqual(want, sink.size.?);
    log.warn("T163: popup asked for {d}x{d} physical", .{ want.w, want.h });

    const popup = sink.pane() orelse return error.NoPopupPane;
    try waitFor(&msg, 30, popupSettled, popup);
    try testing.expectEqual(State.ready, popup.state);

    // THE ORACLE. The opener kept the handle `window.open()` returned and wrote
    // a document through it. That document can only land in this pane if the
    // pane IS the window the runtime handed the script — which is precisely
    // what `put_NewWindow` buys, and what opening a pane of our own at the same
    // location would not. The title arrives over `DocumentTitleChanged`.
    try waitFor(&msg, 30, popupWroteTitle, popup);
    try testing.expectEqualStrings(PopupPage.popup_title, popup.title.?);
    log.warn("T163: the opener wrote into the adopted pane", .{});

    // ------------------------------------------------------------------
    // `window.close()` on that handle closes the adopted pane.
    // ------------------------------------------------------------------
    try testing.expect(!sink.closed);
    opener.executeScript(alloc, "window.__w.close()");
    try waitFor(&msg, 30, popupWasClosed, &opener);
    try testing.expect(sink.closed);
    log.warn("T163: window.close() reached the pane's close action", .{});

    // ------------------------------------------------------------------
    // …and the OTHER leg: an http(s) popup still leaves for the browser. This
    // is the positive control for every "was adopted" claim above — without it
    // a routing bug that adopted everything would look identical.
    // ------------------------------------------------------------------
    var web_buf: [96]u8 = undefined;
    const web_url = try std.fmt.bufPrint(
        &web_buf,
        "http://127.0.0.1:{d}/elsewhere.html",
        .{page.port},
    );
    var script_buf: [192]u8 = undefined;
    const script = try std.fmt.bufPrint(&script_buf, "window.open('{s}')", .{web_url});
    opener.executeScript(alloc, script);
    waitFor(&msg, 30, aLinkWasRouted, &opener) catch |err| {
        // The two ways this leg goes wrong are worth telling apart in the log:
        // the popup was ADOPTED instead of routed (a routing bug — `seen` grew,
        // and the adoption line above names where it went), or nothing happened
        // at all (the script or the event never arrived).
        log.err(
            "T163: the http popup never reached the browser; adoptions={d}, last location='{s}'",
            .{ sink.seen, sink.location() },
        );
        return err;
    };
    try testing.expectEqual(@as(usize, 1), links.entries.items.len);
    var expect_buf: [128]u8 = undefined;
    const expected = try std.fmt.bufPrint(&expect_buf, "browser:{s}", .{web_url});
    try testing.expectEqualStrings(expected, links.entries.items[0]);
    // And it did NOT also become a pane.
    try testing.expectEqual(@as(u32, 1), sink.seen);
    log.warn("T163: an http popup still reached the default browser", .{});

    // ------------------------------------------------------------------
    // The gesture half of the Ctrl escape hatch (T860), measured live.
    //
    // The hatch is Mac's Cmd-held CLICK, and win32 has no modifier on the
    // event, so it pairs a desktop-wide key read with the runtime's
    // `IsUserInitiated`. That flag has to be REAL for the pairing to mean
    // anything, and here it is: the first popup is the opener page's own
    // load-time `window.open()` — nobody clicked anything — and the runtime
    // says so.
    //
    // The second value is recorded and NOT asserted on purpose: it came from
    // `ExecuteScript`, which carries a transient user gesture of its own, so it
    // reads `true` and would say nothing about a page acting alone. Finding
    // that out is why this pair exists rather than one slot.
    // ------------------------------------------------------------------
    try testing.expectEqual(@as(?bool, false), first_popup_user_initiated);
    log.warn(
        "T163: gesture flags: page's own window.open()={?}, ExecuteScript's={?}",
        .{ first_popup_user_initiated, last_popup_user_initiated },
    );

    // ------------------------------------------------------------------
    // THE ESCAPE HATCH, live, and the positive control for the leg above.
    //
    // Everything so far says an http popup leaves for the browser. On its own
    // that is also what a broken Ctrl hatch looks like, so the same popup is
    // now opened with Ctrl DOWN and must land here instead. Two claims in one:
    // the hatch reaches the COM handshake at all (it had no live coverage
    // before — only `viewer_popup`'s pure decision), and the routing above was
    // the no-Ctrl answer rather than the only answer.
    //
    // This is also the T860 mechanism, executable: with the pre-fix code, THIS
    // is what a stray desktop Ctrl did to the leg above — an adoption where a
    // browser hand-off belonged, and (before the sink held a list) a leaked
    // pane reported against whatever test ran next.
    // ------------------------------------------------------------------
    // The leg below drives its popup through `ExecuteScript`, and the hatch now
    // needs a gesture as well as the key — so it rests on `ExecuteScript`
    // carrying one. Stated, so that if a future runtime stops granting it this
    // leg fails by NAME instead of as a baffling "Ctrl did nothing".
    try testing.expectEqual(@as(?bool, true), last_popup_user_initiated);

    mods_probe = &struct {
        fn f() LinkMods {
            return .{ .ctrl = true };
        }
    }.f;
    const links_before = links.entries.items.len;
    opener.executeScript(alloc, script);
    waitFor(&msg, 30, struct {
        fn ready(p: *ViewerPane) bool {
            _ = p;
            const s = popup_sink orelse return false;
            return s.seen >= 2;
        }
    }.ready, &opener) catch |err| {
        log.err(
            "T163: Ctrl did not keep the http popup here; adoptions={d}, routed={d}",
            .{ sink.seen, links.entries.items.len },
        );
        return err;
    };
    try testing.expectEqual(@as(u32, 2), sink.seen);
    try testing.expectEqualStrings(web_url, sink.location());
    // …and it did NOT also go to the browser.
    try testing.expectEqual(links_before, links.entries.items.len);
    log.warn("T163: with Ctrl held, the same http popup stayed in ghoztty", .{});
}

// ----------------------------------------------------------------------
// A real press, for tests that need one (T927)
// ----------------------------------------------------------------------
//
// `ExecuteScript` is the way these tests drive a page, and it is the wrong
// tool exactly when the claim is about a USER: it runs with user activation of
// its own, so a script click and a person's click look the same to
// `IsUserInitiated` (T825 and T860 both measured that the hard way), while the
// click event it produces says `isTrusted: false` - a page that checks, or a
// browser feature that does, sees a synthetic click. `testPressElement` is the
// other thing: a press through the DevTools input domain
// (`Input.dispatchMouseEvent`), which Chromium delivers down the same path as
// a mouse, so the page sees a trusted click and the runtime a user gesture.
//
// It works on a hidden test window with the controller hidden too (measured
// for T927), so it needs no desktop, no focus and no `SendInput` - which is
// dead on the background desktop the acceptance scripts run on anyway.
//
// T825 tried this route and recorded it as inert. It is not: pressed and
// released both return S_OK and the page sees the click, with a completion
// handler or with null. What that attempt did not have is the thing
// `testPressElement` adds - aiming. A press lands on whatever is at (x, y) in
// CSS pixels of the viewport, and a one-word link is a small target; the
// element's own box is measured first so the press cannot miss it.

/// The centre of element `id`, in the CSS pixels `Input.dispatchMouseEvent`
/// takes, after scrolling it into view. `error.NoSuchElement` when the page
/// has no such element, rather than a press at the origin that "did nothing".
fn testElementCenter(pane: *ViewerPane, alloc: Allocator, id: []const u8) ![2]f64 {
    for (id) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_'))
        return error.BadElementId;
    const c = pane.controller orelse return error.NoController;
    const web = c.coreWebView() orelse return error.NoWebView;
    defer web.release();

    const js = try std.fmt.allocPrint(alloc,
        \\(function () {{
        \\  var e = document.getElementById("{s}");
        \\  if (!e) return null;
        \\  e.scrollIntoView({{ block: "center", inline: "center" }});
        \\  var r = e.getBoundingClientRect();
        \\  return [r.left + r.width / 2, r.top + r.height / 2];
        \\}})()
    , .{id});
    defer alloc.free(js);
    const wide = try std.unicode.utf8ToUtf16LeAllocZ(alloc, js);
    defer alloc.free(wide);

    const Probe = struct {
        done: bool = false,
        ok: bool = false,
        text: [256]u8 = undefined,
        len: usize = 0,

        fn onDone(p: *@This(), result: com.HRESULT, value: ?[*:0]const u16) com.HRESULT {
            p.done = true;
            p.ok = !com.failed(result);
            if (value) |v| p.len = utf16_text.toUtf8Truncating(&p.text, std.mem.span(v));
            return com.S_OK;
        }
    };
    var probe: Probe = .{};
    const handler = try com.Callback(iface.IID_ExecuteScriptCompletedHandler, Probe.onDone)
        .create(alloc, &probe);
    defer handler.release();
    if (!web.executeScript(wide.ptr, @ptrCast(handler))) return error.ScriptRefused;
    if (!testPumpUntil(&probe.done)) return error.ScriptTimeout;
    if (!probe.ok) return error.ScriptFailed;

    const text = probe.text[0..probe.len];
    if (std.mem.eql(u8, text, "null")) return error.NoSuchElement;
    const parsed = std.json.parseFromSlice([2]f64, alloc, text, .{}) catch {
        log.warn("testElementCenter: '{s}' answered '{s}'", .{ id, text });
        return error.BadElementRect;
    };
    defer parsed.deinit();
    return parsed.value;
}

/// One left press and release at (x, y), each confirmed by its completion
/// handler before this returns - so a caller's next wait starts after the
/// click was delivered, not while it is still in flight.
fn testPressAt(pane: *ViewerPane, alloc: Allocator, x: f64, y: f64) !void {
    const c = pane.controller orelse return error.NoController;
    const web = c.coreWebView() orelse return error.NoWebView;
    defer web.release();

    const Done = struct {
        done: bool = false,
        hr: com.HRESULT = com.S_OK,

        fn onDone(p: *@This(), result: com.HRESULT, value: ?[*:0]const u16) com.HRESULT {
            _ = value;
            p.done = true;
            p.hr = result;
            return com.S_OK;
        }
    };
    const Handler = com.Callback(iface.IID_CallDevToolsProtocolMethodCompletedHandler, Done.onDone);

    const phases = [_]struct { kind: []const u8, buttons: u8 }{
        .{ .kind = "mousePressed", .buttons = 1 },
        .{ .kind = "mouseReleased", .buttons = 0 },
    };
    for (phases) |ph| {
        const params = try std.fmt.allocPrint(
            alloc,
            "{{\"type\":\"{s}\",\"x\":{d},\"y\":{d},\"button\":\"left\",\"buttons\":{d},\"clickCount\":1}}",
            .{ ph.kind, x, y, ph.buttons },
        );
        defer alloc.free(params);
        const wide = try std.unicode.utf8ToUtf16LeAllocZ(alloc, params);
        defer alloc.free(wide);

        var done: Done = .{};
        const handler = try Handler.create(alloc, &done);
        defer handler.release();
        if (!web.callDevToolsProtocolMethod(
            std.unicode.utf8ToUtf16LeStringLiteral("Input.dispatchMouseEvent"),
            wide.ptr,
            @ptrCast(handler),
        )) return error.PressRefused;
        if (!testPumpUntil(&done.done)) return error.PressTimeout;
        if (com.failed(done.hr)) {
            log.warn("testPressAt: {s} answered hr=0x{x}", .{ ph.kind, @as(u32, @bitCast(done.hr)) });
            return error.PressFailed;
        }
    }
}

/// The page's live JS heap in bytes after a forced collection (T3047): the
/// DevTools `Runtime.getHeapUsage` figure, which - unlike
/// `performance.memory` - is exact rather than bucketed.
fn testHeapUsed(web: *iface.ICoreWebView2, alloc: Allocator) !u64 {
    const Done = struct {
        done: bool = false,
        hr: com.HRESULT = com.S_OK,
        buf: [256]u8 = undefined,
        len: usize = 0,

        fn onDone(p: *@This(), result: com.HRESULT, value: ?[*:0]const u16) com.HRESULT {
            p.done = true;
            p.hr = result;
            p.len = if (value) |v| utf16_text.toUtf8Truncating(&p.buf, std.mem.span(v)) else 0;
            return com.S_OK;
        }
    };
    const Handler = com.Callback(iface.IID_CallDevToolsProtocolMethodCompletedHandler, Done.onDone);
    const calls = [_][:0]const u16{
        std.unicode.utf8ToUtf16LeStringLiteral("HeapProfiler.collectGarbage"),
        std.unicode.utf8ToUtf16LeStringLiteral("Runtime.getHeapUsage"),
    };
    var done: Done = .{};
    for (calls) |method| {
        done = .{};
        const handler = try Handler.create(alloc, &done);
        defer handler.release();
        if (!web.callDevToolsProtocolMethod(method.ptr, std.unicode.utf8ToUtf16LeStringLiteral("{}"), @ptrCast(handler)))
            return error.HeapRefused;
        if (!testPumpUntil(&done.done)) return error.HeapTimeout;
        if (com.failed(done.hr)) return error.HeapFailed;
    }
    const Usage = struct { usedSize: f64 };
    const parsed = try std.json.parseFromSlice(Usage, alloc, done.buf[0..done.len], .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    return @intFromFloat(parsed.value.usedSize);
}

/// A real press on the middle of element `id` (see the block comment above).
fn testPressElement(pane: *ViewerPane, alloc: Allocator, id: []const u8) !void {
    const at = try testElementCenter(pane, alloc, id);
    try testPressAt(pane, alloc, at[0], at[1]);
}

/// Pump this thread's messages until `flag` is set; false after 15s. Both
/// completion handlers above arrive on this thread's message loop.
fn testPumpUntil(flag: *const bool) bool {
    var msg: w32.MSG = undefined;
    var timer = std.time.Timer.start() catch return false;
    while (timer.read() < 15 * std.time.ns_per_s) {
        while (w32.PeekMessageW(&msg, null, 0, 0, w32.PM_REMOVE) != 0) {
            _ = w32.TranslateMessage(&msg);
            _ = w32.DispatchMessageW(&msg);
        }
        if (flag.*) return true;
        std.Thread.sleep(10 * std.time.ns_per_ms);
    }
    return flag.*;
}

fn t927Reported(p: *ViewerPane, want: []const u8) bool {
    const got = p.active_heading orelse return false;
    return std.mem.eql(u8, got, want);
}

test "T927: a harness press is a real click, and an ExecuteScript click is not" {
    // Live, like the host floor: the claim is about what the runtime does with
    // a press, which nothing short of the runtime can answer.
    const alloc = testing.allocator;

    var test_profile = try webview2.TestProfile.begin(alloc);
    defer test_profile.end();
    _ = w32.CoInitializeEx(null, w32.COINIT_APARTMENTTHREADED);

    const hinstance = w32.GetModuleHandleW(null);
    _ = registerClass(hinstance);
    defer _ = w32.UnregisterClassW(CLASS_NAME, hinstance);

    // Hidden, on purpose: the press has to work where the lanes run.
    const parent_class = std.unicode.utf8ToUtf16LeStringLiteral("GhozttyPressTestParent");
    const pc = w32.WNDCLASSEXW{
        .cbSize = @sizeOf(w32.WNDCLASSEXW),
        .style = 0,
        .lpfnWndProc = &w32.DefWindowProcW,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = hinstance,
        .hIcon = null,
        .hCursor = null,
        .hbrBackground = null,
        .lpszMenuName = null,
        .lpszClassName = parent_class,
        .hIconSm = null,
    };
    _ = w32.RegisterClassExW(&pc);
    defer _ = w32.UnregisterClassW(parent_class, hinstance);
    const parent = w32.CreateWindowExW(
        0,
        parent_class,
        std.unicode.utf8ToUtf16LeStringLiteral("press test"),
        w32.WS_OVERLAPPEDWINDOW,
        0,
        0,
        800,
        600,
        null,
        null,
        hinstance,
        null,
    ) orelse return error.Win32Error;
    defer _ = w32.DestroyWindow(parent);

    var host = webview2.Host.init(alloc);
    defer host.deinit();

    // No modifiers, stated rather than sampled (T860): the routed leg below
    // reads the keyboard, and a Ctrl held at this desk must not turn its
    // browser hand-off into a split.
    mods_probe = &struct {
        fn f() LinkMods {
            return .{};
        }
    }.f;
    defer mods_probe = null;
    // The browser leg must never reach `ShellExecuteW` from a test lane.
    var links: LinkSink = .{ .alloc = alloc };
    defer links.deinit();
    link_sink = &links;
    defer link_sink = null;

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);

    // Two small targets well away from the origin and from each other, so a
    // press that is not AIMED cannot land on the right one by accident. Each
    // reports through the viewer bridge, the same channel T825's mock uses.
    try tmp.dir.writeFile(.{ .sub_path = "press.html", .data =
        \\<!doctype html><meta charset="utf-8"><title>t927</title>
        \\<style>body{margin:0}#b{position:absolute;left:300px;top:260px}#out{position:absolute;left:40px;top:1400px}</style>
        \\<button id="b">press</button>
        \\<a id="out" href="https://t927.invalid/away">out</a>
        \\<script>
        \\function rep(id) {
        \\  var w = window.webkit && window.webkit.messageHandlers
        \\    && window.webkit.messageHandlers.viewerTOC;
        \\  if (w) w.postMessage({ type: "active", id: id });
        \\}
        \\window.rep = rep;
        \\document.getElementById("b").addEventListener("click", function (e) {
        \\  rep("click:" + e.isTrusted);
        \\});
        \\rep("ready");
        \\</script>
        \\
    });
    const page_path = try std.fs.path.join(alloc, &.{ dir_path, "press.html" });
    defer alloc.free(page_path);

    var pane: ViewerPane = .{};
    defer pane.deinit(alloc);
    {
        var id_bytes: [16]u8 = undefined;
        std.crypto.random.bytes(&id_bytes);
        _ = pane_id_mod.format(&pane.pane_id, id_bytes);
    }
    try settleLiveEnvironment(alloc, &host, "T927");
    try pane.createHostWindow(hinstance, parent, .{ .left = 0, .top = 0, .right = 640, .bottom = 480 });
    try pane.navigate(alloc, page_path);
    try useSourceViewerAssets(&pane, alloc); // T4175: never the user's install
    pane.start(alloc, &host);

    var msg: w32.MSG = undefined;
    try settleLiveController(&pane, "T927");
    if (pane.state == .failed) {
        log.warn("SKIPPED live press test, no usable runtime: {s}", .{@tagName(pane.failure.?)});
        return;
    }
    try waitFor(&msg, 30, struct {
        fn ready(p: *ViewerPane) bool {
            return t927Reported(p, "ready");
        }
    }.ready, &pane);

    // Aiming is measured, not assumed: an element the page does not have is
    // an error with a name, never a press at (0, 0).
    try testing.expectError(error.NoSuchElement, testElementCenter(&pane, alloc, "missing"));

    // THE CLAIM: a harness press is a click the page trusts.
    try testPressElement(&pane, alloc, "b");
    try waitFor(&msg, 30, struct {
        fn ready(p: *ViewerPane) bool {
            return t927Reported(p, "click:true");
        }
    }.ready, &pane);

    // …and the control that makes it mean something: the stand-in every other
    // test here uses produces a click the page can tell is synthetic. Without
    // this leg, a page that reported `true` for everything would pass above.
    pane.executeScript(alloc, "document.getElementById('b').click()");
    try waitFor(&msg, 30, struct {
        fn ready(p: *ViewerPane) bool {
            return t927Reported(p, "click:false");
        }
    }.ready, &pane);

    // End to end through the one gate that needed this (T825): a real press
    // on a link out of a live page is a user's click, so it is cancelled here
    // and handed to the browser. `#out` sits below the fold, so this leg also
    // proves the element is scrolled to before it is pressed.
    try testing.expectEqual(@as(usize, 0), links.entries.items.len);
    try testPressElement(&pane, alloc, "out");
    try waitFor(&msg, 30, aLinkWasRouted, &pane);
    try testing.expectEqual(@as(usize, 1), links.entries.items.len);
    try testing.expectEqualStrings("browser:https://t927.invalid/away", links.entries.items[0]);
}

/// Kill the pane's renderer the way memory pressure would (T3107): DevTools'
/// `Page.crash`. No completion handler - the process that would answer it is
/// the one being killed.
fn testCrashRenderer(pane: *ViewerPane) !void {
    const c = pane.controller orelse return error.NoController;
    const web = c.coreWebView() orelse return error.NoWebView;
    defer web.release();
    try viewer_crash_probe.crashRenderer(testing.allocator, web);
}

/// `waitFor` on what a crash or a kill should bring; a timeout also prints
/// what the crash or kill did and what the box looks like (T3641).
fn waitAfterCrash(msg: *w32.MSG, ready: *const fn (*ViewerPane) bool, pane: *ViewerPane) !void {
    waitFor(msg, 30, ready, pane) catch |err| {
        const web = if (pane.controller) |c| c.coreWebView() else null;
        defer if (web) |v| v.release();
        viewer_crash_probe.logEvidence(pane.paneId(), web);
        return err;
    };
}

/// Hand the page an input event (T3147). Chromium's hang monitor is driven by
/// input the renderer has not acknowledged, so a busy page nobody touches is
/// never reported unresponsive at all; a user scrolling or hovering is what
/// makes WebView2 say so.
fn testPokePage(pane: *ViewerPane) void {
    const c = pane.controller orelse return;
    const web = c.coreWebView() orelse return;
    defer web.release();
    _ = web.callDevToolsProtocolMethod(
        std.unicode.utf8ToUtf16LeStringLiteral("Input.dispatchMouseEvent"),
        std.unicode.utf8ToUtf16LeStringLiteral("{\"type\":\"mouseMoved\",\"x\":20,\"y\":20}"),
        null,
    );
}

test "T3147: a viewer page that is only slow is left alone, not reloaded or closed as a crash" {
    // Live: the claim is about how WebView2 reports a renderer that is busy
    // rather than dead, which nothing short of the runtime can answer.
    const alloc = testing.allocator;

    var test_profile = try webview2.TestProfile.begin(alloc);
    defer test_profile.end();
    _ = w32.CoInitializeEx(null, w32.COINIT_APARTMENTTHREADED);

    const hinstance = w32.GetModuleHandleW(null);
    _ = registerClass(hinstance);
    defer _ = w32.UnregisterClassW(CLASS_NAME, hinstance);

    const parent_class = std.unicode.utf8ToUtf16LeStringLiteral("GhozttyHangTestParent");
    const pc = w32.WNDCLASSEXW{
        .cbSize = @sizeOf(w32.WNDCLASSEXW),
        .style = 0,
        .lpfnWndProc = &w32.DefWindowProcW,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = hinstance,
        .hIcon = null,
        .hCursor = null,
        .hbrBackground = null,
        .lpszMenuName = null,
        .lpszClassName = parent_class,
        .hIconSm = null,
    };
    _ = w32.RegisterClassExW(&pc);
    defer _ = w32.UnregisterClassW(parent_class, hinstance);
    const parent = w32.CreateWindowExW(
        0,
        parent_class,
        std.unicode.utf8ToUtf16LeStringLiteral("hang test"),
        w32.WS_OVERLAPPEDWINDOW,
        0,
        0,
        800,
        600,
        null,
        null,
        hinstance,
        null,
    ) orelse return error.Win32Error;
    defer _ = w32.DestroyWindow(parent);

    var host = webview2.Host.init(alloc);
    defer host.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    try tmp.dir.writeFile(.{ .sub_path = "doc.md", .data = "# One\n\ntext\n\n## Two\n" });
    const doc_path = try std.fs.path.join(alloc, &.{ dir_path, "doc.md" });
    defer alloc.free(doc_path);

    var pane: ViewerPane = .{};
    defer pane.deinit(alloc);
    {
        var id_bytes: [16]u8 = undefined;
        std.crypto.random.bytes(&id_bytes);
        _ = pane_id_mod.format(&pane.pane_id, id_bytes);
    }
    try settleLiveEnvironment(alloc, &host, "T3147");
    try useSourceViewerAssets(&pane, alloc);
    try pane.createHostWindow(hinstance, parent, .{ .left = 0, .top = 0, .right = 640, .bottom = 480 });
    try pane.navigate(alloc, doc_path);
    pane.start(alloc, &host);

    var msg: w32.MSG = undefined;
    try settleLiveController(&pane, "T3147");
    if (pane.state == .failed) {
        log.warn("SKIPPED live slow-page test, no usable runtime: {s}", .{@tagName(pane.failure.?)});
        return;
    }
    const Ready = struct {
        fn rendered(p: *ViewerPane) bool {
            return p.page_loaded and p.mode == .markdown and p.headings.len == 2;
        }
    };
    try waitFor(&msg, 30, Ready.rendered, &pane);

    // Short grace so the test need not wait the real half minute; what is
    // under test is WebView2's report and the pane's answer to it.
    pane.hang_grace_ms = 5 * std.time.ms_per_s;

    // 1. SLOW: a script keeps the page's only thread busy - a big render, a
    // heavy site - past the moment WebView2 calls it unresponsive (about 15 s
    // after input it could not take), then finishes inside the grace period.
    // The renderer is alive the whole time.
    try testHangPage(&pane, 19 * std.time.ms_per_s);
    try testPumpWhilePoking(&msg, &pane, 26 * std.time.ms_per_s);
    // WebView2 did report it - otherwise this proves nothing...
    try testing.expect(pane.process_hang_reports >= 1);
    // THE CLAIM: ...and it was never treated as a crash - no reload, no
    // restart spent, no error card - and the page is still the loaded one.
    try testing.expectEqual(@as(u32, 0), pane.process_reloads);
    try testing.expectEqual(@as(u32, 0), pane.hang_kills);
    try testing.expectEqual(@as(usize, 0), pane.process_restarts.len);
    try testing.expectEqual(State.ready, pane.state);
    try testing.expect(pane.controller != null);
    try testing.expect(!pane.hang_watch.armed);
    try testing.expect(Ready.rendered(&pane));

    // 2. STUCK: a page that never comes back by itself has its renderer ended,
    // once, and is reloaded and on screen again.
    const reports_before = pane.process_hang_reports;
    try testHangPage(&pane, 600 * std.time.ms_per_s);
    try testPumpWhilePoking(&msg, &pane, 24 * std.time.ms_per_s);
    try testing.expect(pane.process_hang_reports > reports_before);
    try waitFor(&msg, 30, struct {
        fn back(p: *ViewerPane) bool {
            return p.process_reloads >= 1 and Ready.rendered(p);
        }
    }.back, &pane);
    try testing.expectEqual(@as(u32, 1), pane.hang_kills);
    try testing.expectEqual(@as(u32, 1), pane.process_reloads);
    try testing.expectEqual(@as(usize, 1), pane.process_restarts.len);
    try testing.expectEqual(State.ready, pane.state);
}

test "T4633: retiring a web view clears controller-scoped hang and navigation claims" {
    var pane: ViewerPane = .{};
    try testing.expect(pane.hang_watch.reported());
    pane.self_nav_pending = 2;
    pane.releaseWebView(testing.allocator);
    try testing.expect(!pane.hang_watch.armed);
    try testing.expectEqual(@as(u8, 0), pane.self_nav_pending);
    try testing.expect(pane.hang_watch.reported()); // a replacement may watch its own page
}
/// Keep the page's main thread busy for `ms` (T3147).
fn testHangPage(pane: *ViewerPane, ms: u32) !void {
    var buf: [160]u8 = undefined;
    const js = try std.fmt.bufPrint(&buf, "setTimeout(function(){{var e=Date.now()+{d};while(Date.now()<e){{}}}},0);", .{ms});
    pane.executeScript(testing.allocator, js);
}

/// Pump the pane's messages for `ms`, handing the page an input event every
/// two seconds - the input a hung page cannot take is what makes WebView2
/// call it unresponsive (T3147).
fn testPumpWhilePoking(msg: *w32.MSG, pane: *ViewerPane, ms: u32) !void {
    var clock = try std.time.Timer.start();
    var next_poke: u64 = 0;
    var seen = pane.process_hang_reports;
    while (clock.read() < @as(u64, ms) * std.time.ns_per_ms) {
        while (w32.PeekMessageW(msg, null, 0, 0, w32.PM_REMOVE) != 0) {
            _ = w32.TranslateMessage(msg);
            _ = w32.DispatchMessageW(msg);
        }
        if (clock.read() >= next_poke) {
            next_poke += 2 * std.time.ns_per_s;
            testPokePage(pane);
        }
        if (pane.process_hang_reports != seen) {
            seen = pane.process_hang_reports;
            log.warn("T3147: unresponsive report {d} at {d} ms", .{ seen, clock.read() / std.time.ns_per_ms });
        }
        std.Thread.sleep(20 * std.time.ns_per_ms);
    }
}

test "T3107: a pane whose renderer dies loads its page again, and gives up with a card past the cap" {
    // Live: the claim is about what WebView2 reports when its renderer dies,
    // which nothing short of the runtime can answer.
    const alloc = testing.allocator;

    var test_profile = try webview2.TestProfile.begin(alloc);
    defer test_profile.end();
    _ = w32.CoInitializeEx(null, w32.COINIT_APARTMENTTHREADED);

    const hinstance = w32.GetModuleHandleW(null);
    _ = registerClass(hinstance);
    defer _ = w32.UnregisterClassW(CLASS_NAME, hinstance);

    const parent_class = std.unicode.utf8ToUtf16LeStringLiteral("GhozttyCrashTestParent");
    const pc = w32.WNDCLASSEXW{
        .cbSize = @sizeOf(w32.WNDCLASSEXW),
        .style = 0,
        .lpfnWndProc = &w32.DefWindowProcW,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = hinstance,
        .hIcon = null,
        .hCursor = null,
        .hbrBackground = null,
        .lpszMenuName = null,
        .lpszClassName = parent_class,
        .hIconSm = null,
    };
    _ = w32.RegisterClassExW(&pc);
    defer _ = w32.UnregisterClassW(parent_class, hinstance);
    const parent = w32.CreateWindowExW(
        0,
        parent_class,
        std.unicode.utf8ToUtf16LeStringLiteral("crash test"),
        w32.WS_OVERLAPPEDWINDOW,
        0,
        0,
        800,
        600,
        null,
        null,
        hinstance,
        null,
    ) orelse return error.Win32Error;
    defer _ = w32.DestroyWindow(parent);

    var host = webview2.Host.init(alloc);
    defer host.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    try tmp.dir.writeFile(.{ .sub_path = "doc.md", .data = "# One\n\ntext\n\n## Two\n" });
    const doc_path = try std.fs.path.join(alloc, &.{ dir_path, "doc.md" });
    defer alloc.free(doc_path);

    var pane: ViewerPane = .{};
    defer pane.deinit(alloc);
    {
        var id_bytes: [16]u8 = undefined;
        std.crypto.random.bytes(&id_bytes);
        _ = pane_id_mod.format(&pane.pane_id, id_bytes);
    }
    try settleLiveEnvironment(alloc, &host, "T3107");
    // Set before `start`, which resolves the directory only while it is null:
    // the markdown template must come from this tree, never the user's install
    // (T4169).
    try useSourceViewerAssets(&pane, alloc);
    try pane.createHostWindow(hinstance, parent, .{ .left = 0, .top = 0, .right = 640, .bottom = 480 });
    try pane.navigate(alloc, doc_path);
    pane.start(alloc, &host);

    var msg: w32.MSG = undefined;
    try settleLiveController(&pane, "T3107");
    if (pane.state == .failed) {
        log.warn("SKIPPED live renderer-crash test, no usable runtime: {s}", .{@tagName(pane.failure.?)});
        return;
    }
    const Ready = struct {
        fn rendered(p: *ViewerPane) bool {
            return p.page_loaded and p.mode == .markdown and p.headings.len == 2;
        }
    };
    try waitFor(&msg, 30, Ready.rendered, &pane);

    // Hidden first (T3146): the renderer of a pane nobody can see dies, and no
    // new one is started until the pane is shown - then exactly one reload.
    pane.setVisible(false);
    try testCrashRenderer(&pane);
    try waitAfterCrash(&msg, struct {
        fn deferred(p: *ViewerPane) bool {
            return p.process_reload_gate.owed;
        }
    }.deferred, &pane);
    {
        // Give a wrongly-issued reload every chance to show itself.
        var settle = try std.time.Timer.start();
        while (settle.read() < 2 * std.time.ns_per_s) {
            while (w32.PeekMessageW(&msg, null, 0, 0, w32.PM_REMOVE) != 0) {
                _ = w32.TranslateMessage(&msg);
                _ = w32.DispatchMessageW(&msg);
            }
            std.Thread.sleep(10 * std.time.ns_per_ms);
        }
    }
    try testing.expectEqual(@as(u32, 0), pane.process_reloads);
    try testing.expect(!pane.page_loaded);
    pane.setVisible(true);
    try waitFor(&msg, 30, struct {
        fn reloaded(p: *ViewerPane) bool {
            return p.process_reloads >= 1 and Ready.rendered(p);
        }
    }.reloaded, &pane);
    try testing.expectEqual(@as(u32, 1), pane.process_reloads);
    try testing.expect(!pane.process_reload_gate.owed);

    // THE CLAIM, for the rest of the budget: the renderer dies, the pane
    // notices, and the document is on screen again - its headings re-rendered
    // into a new page.
    inline for (2..viewer_process.restart_limit + 1) |n| {
        try testCrashRenderer(&pane);
        try waitAfterCrash(&msg, struct {
            fn reloaded(p: *ViewerPane) bool {
                return p.process_reloads >= n and Ready.rendered(p);
            }
        }.reloaded, &pane);
        try testing.expectEqual(State.ready, pane.state);
    }

    // Past the cap inside the minute: no fourth respawn. The controller is
    // closed and the pane says why rather than staying blank.
    try testCrashRenderer(&pane);
    try waitAfterCrash(&msg, struct {
        fn gaveUp(p: *ViewerPane) bool {
            return p.state == .failed;
        }
    }.gaveUp, &pane);
    try testing.expectEqual(webview2.Failure.page_keeps_crashing, pane.failure.?);
    try testing.expect(pane.controller == null);
    try testing.expectEqual(@as(u32, viewer_process.restart_limit), pane.process_reloads);
}

/// Kill the browser process the pane's environment runs in (T3115), the way a
/// crash or an over-eager task manager would: TerminateProcess on the pid the
/// web view reports. The whole tree goes with it.
fn testKillBrowser(pane: *ViewerPane) !void {
    const c = pane.controller orelse return error.NoController;
    const web = c.coreWebView() orelse return error.NoWebView;
    defer web.release();
    const pid = web.browserProcessId() orelse return error.NoBrowserPid;
    try viewer_crash_probe.killBrowser(pid);
}

test "T3115: viewer panes whose browser process dies come back on one new environment, and give up with a card past the cap" {
    // Live: the claim is about what WebView2 reports when its browser process
    // dies and whether a fresh environment can be stood up behind it, which
    // nothing short of the runtime can answer.
    const alloc = testing.allocator;

    var test_profile = try webview2.TestProfile.begin(alloc);
    defer test_profile.end();
    _ = w32.CoInitializeEx(null, w32.COINIT_APARTMENTTHREADED);

    const hinstance = w32.GetModuleHandleW(null);
    _ = registerClass(hinstance);
    defer _ = w32.UnregisterClassW(CLASS_NAME, hinstance);

    const parent_class = std.unicode.utf8ToUtf16LeStringLiteral("GhozttyBrowserDeathTestParent");
    const pc = w32.WNDCLASSEXW{
        .cbSize = @sizeOf(w32.WNDCLASSEXW),
        .style = 0,
        .lpfnWndProc = &w32.DefWindowProcW,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = hinstance,
        .hIcon = null,
        .hCursor = null,
        .hbrBackground = null,
        .lpszMenuName = null,
        .lpszClassName = parent_class,
        .hIconSm = null,
    };
    _ = w32.RegisterClassExW(&pc);
    defer _ = w32.UnregisterClassW(parent_class, hinstance);
    const parent = w32.CreateWindowExW(
        0,
        parent_class,
        std.unicode.utf8ToUtf16LeStringLiteral("browser death test"),
        w32.WS_OVERLAPPEDWINDOW,
        0,
        0,
        1300,
        600,
        null,
        null,
        hinstance,
        null,
    ) orelse return error.Win32Error;
    defer _ = w32.DestroyWindow(parent);

    var host = webview2.Host.init(alloc);
    defer host.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    try tmp.dir.writeFile(.{ .sub_path = "doc.md", .data = "# One\n\ntext\n\n## Two\n" });
    const doc_path = try std.fs.path.join(alloc, &.{ dir_path, "doc.md" });
    defer alloc.free(doc_path);

    // Two panes on the one shared environment: a dead browser is reported to
    // both, and only one new environment may come of it.
    var a: ViewerPane = .{};
    defer a.deinit(alloc);
    var b: ViewerPane = .{};
    defer b.deinit(alloc);
    for ([_]*ViewerPane{ &a, &b }) |pane| {
        var id_bytes: [16]u8 = undefined;
        std.crypto.random.bytes(&id_bytes);
        _ = pane_id_mod.format(&pane.pane_id, id_bytes);
    }
    try settleLiveEnvironment(alloc, &host, "T3115");
    const first_generation = host.generation;
    try useSourceViewerAssets(&a, alloc);
    try useSourceViewerAssets(&b, alloc);
    try a.createHostWindow(hinstance, parent, .{ .left = 0, .top = 0, .right = 640, .bottom = 480 });
    try b.createHostWindow(hinstance, parent, .{ .left = 650, .top = 0, .right = 1290, .bottom = 480 });
    try a.navigate(alloc, doc_path);
    try b.navigate(alloc, doc_path);
    a.start(alloc, &host);
    b.start(alloc, &host);

    var msg: w32.MSG = undefined;
    try settleLiveController(&a, "T3115 a");
    try settleLiveController(&b, "T3115 b");
    if (a.state == .failed or b.state == .failed) {
        log.warn("SKIPPED live browser-death test, no usable runtime: {s}", .{@tagName((if (a.state == .failed) a else b).failure.?)});
        return;
    }
    const Both = struct {
        var other: *ViewerPane = undefined;
        fn rendered(p: *const ViewerPane) bool {
            return p.state == .ready and p.page_loaded and p.mode == .markdown and p.headings.len == 2;
        }
        fn up(p: *ViewerPane) bool {
            return rendered(p) and rendered(other);
        }
    };
    Both.other = &b;
    try waitFor(&msg, 30, Both.up, &a);

    // THE CLAIM, up to the cap: the browser dies, both panes notice, and both
    // documents are on screen again - re-rendered on ONE new environment.
    inline for (1..viewer_process.restart_limit + 1) |n| {
        try testKillBrowser(&a);
        try waitAfterCrash(&msg, struct {
            fn back(p: *ViewerPane) bool {
                return p.browser_restarts >= n and Both.other.browser_restarts >= n and Both.up(p);
            }
        }.back, &a);
        try testing.expectEqual(first_generation + n, host.generation);
        try testing.expectEqual(host.generation, a.env_generation);
        try testing.expectEqual(host.generation, b.env_generation);
    }

    // Past the cap inside the minute: no fourth environment. Both panes close
    // their controllers and say why rather than staying blank.
    try testKillBrowser(&a);
    try waitAfterCrash(&msg, struct {
        fn gaveUp(p: *ViewerPane) bool {
            return p.state == .failed and Both.other.state == .failed;
        }
    }.gaveUp, &a);
    try testing.expectEqual(webview2.Failure.browser_process_exited, a.failure.?);
    try testing.expectEqual(webview2.Failure.browser_process_exited, b.failure.?);
    try testing.expect(a.controller == null and b.controller == null);
    try testing.expectEqual(first_generation + viewer_process.restart_limit, host.generation);
}

