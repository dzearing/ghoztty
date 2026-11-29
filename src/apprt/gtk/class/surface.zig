const std = @import("std");
const assert = @import("../../../quirks.zig").inlineAssert;
const Allocator = std.mem.Allocator;
const adw = @import("adw");
const gdk = @import("gdk");
const gio = @import("gio");
const glib = @import("glib");
const gobject = @import("gobject");
const gtk = @import("gtk");

const apprt = @import("../../../apprt.zig");
const build_config = @import("../../../build_config.zig");
const configpkg = @import("../../../config.zig");
const datastruct = @import("../../../datastruct/main.zig");
const font = @import("../../../font/main.zig");
const input = @import("../../../input.zig");
const internal_os = @import("../../../os/main.zig");
const renderer = @import("../../../renderer.zig");
const terminal = @import("../../../terminal/main.zig");
const CoreSurface = @import("../../../Surface.zig");
const gresource = @import("../build/gresource.zig");
const ext = @import("../ext.zig");
const gsettings = @import("../gsettings.zig");
const gtk_key = @import("../key.zig");
const ApprtSurface = @import("../Surface.zig");
const Common = @import("../class.zig").Common;
const Application = @import("application.zig").Application;
const Config = @import("config.zig").Config;
const ResizeOverlay = @import("resize_overlay.zig").ResizeOverlay;
const SearchOverlay = @import("search_overlay.zig").SearchOverlay;
const KeyStateOverlay = @import("key_state_overlay.zig").KeyStateOverlay;
const ChildExited = @import("surface_child_exited.zig").SurfaceChildExited;
const ClipboardConfirmationDialog = @import("clipboard_confirmation_dialog.zig").ClipboardConfirmationDialog;
const TitleDialog = @import("title_dialog.zig").TitleDialog;
const Window = @import("window.zig").Window;
const SplitTree = @import("split_tree.zig").SplitTree;
const InspectorWindow = @import("inspector_window.zig").InspectorWindow;
const i18n = @import("../../../os/i18n.zig");
const media = @import("../media.zig");
// The pure UUID helper win32 uses for `$GHOZTTY_PANE_ID` (no OS imports), so
// both frontends mint the same shape of id (docs/claude/cli.md "Pane identity").
const pane_id_mod = @import("../../ipc/pane_id.zig");
const Viewer = @import("../Viewer.zig");
const viewer_chrome = @import("../viewer_chrome.zig");
const appimage_env = @import("../appimage_env.zig");
const IpcHandlers = @import("../IpcHandlers.zig");
const PaneBanner = @import("../PaneBanner.zig");
const PaneDrag = @import("../PaneDrag.zig");
const PaneDragGhost = @import("../PaneDragGhost.zig");
const PaneGrabHandle = @import("../PaneGrabHandle.zig");
const RemoteLink = @import("../RemoteLink.zig");
const RemoteReconnect = @import("../RemoteReconnect.zig");
const disconnect_offer = @import("../disconnect_offer.zig");
const wk = @import("../webkit.zig");
const banner_link = @import("../../win32/banner_link.zig");
const banner_markup = @import("../banner_markup.zig");
const viewer_links = @import("../viewer_links.zig");
// The pure tint math win32 uses (T67): hex parsing, the contrast scheme.
const color_math = @import("../../win32/color_math.zig");
const pane_style = @import("../pane_style.zig");
const pane_hover_tint = @import("../pane_hover_tint.zig");
const pane_busy = @import("../pane_busy.zig");
const Tab = @import("tab.zig").Tab;
const window_seen = @import("../window_seen.zig");
const draw_stats = @import("../draw_stats.zig");

const log = std.log.scoped(.gtk_ghostty_surface);

pub const Surface = extern struct {
    const Self = @This();
    parent_instance: Parent,
    /// The pane's place in its tab's stash (T3596, win32 `PaneView.stash_seq`,
    /// `win32/pane_stash.zig`): 0 on screen, else stashed - out of the layout,
    /// still a leaf of the tree - with the larger number the more recent.
    /// On the instance rather than in `Private` because the shared stash code
    /// reads `view.stash_seq` off any tree's leaf. GObject zero-fills it.
    stash_seq: u64 = 0,
    pub const Parent = adw.Bin;
    pub const Implements = [_]type{gtk.Scrollable};
    pub const getGObjectType = gobject.ext.defineClass(Self, .{
        .name = "GhosttySurface",
        .instanceInit = &init,
        .classInit = &Class.init,
        .parent_class = &Class.parent,
        .private = .{ .Type = Private, .offset = &Private.offset },
        .implements = &.{
            gobject.ext.implement(gtk.Scrollable, .{}),
        },
    });

    /// A SplitTree implementation that stores surfaces.
    pub const Tree = datastruct.SplitTree(Self);

    /// What a relaunch restores INTO one terminal pane (T3397): the agent
    /// session to ATTACH to, the pane's recorded identity, and the quit-time
    /// screen to paint while the agent gap-fills. Borrowed by `new`, which
    /// copies what it keeps.
    pub const Restore = struct {
        /// The agent session to re-ATTACH. Null when the recorded session is
        /// gone (or was never agent-backed): the pane OPENs a fresh shell in
        /// `working_directory` instead.
        session_id: ?[]const u8 = null,
        /// The recorded `$GHOZTTY_PANE_ID`. A re-attached shell keeps the env
        /// it was spawned with, so a fresh id would leave it unable to
        /// address its own pane.
        pane_id: ?[]const u8 = null,
        /// Where a FRESH shell starts (only used without a session to attach).
        working_directory: ?[]const u8 = null,
        /// The decoded quit-time screen snapshot and the agent-stream offset
        /// it reflects (WP-D3). Only meaningful with `session_id`.
        snapshot: ?[]const u8 = null,
        snapshot_offset: u64 = 0,
        /// A VIEWER pane's recorded Home (T3420): where it was opened, which
        /// the restore keeps apart from where it now is (the `view` it is
        /// built on). Its `working_directory` is the viewer's origin
        /// directory - the repository a diff spec re-runs in.
        viewer_home: ?[]const u8 = null,
        /// The pane's banner as its markdown source (T3560), put back
        /// whether the pane re-attaches or opens fresh: it is the pane's own
        /// state, not the session's. Ignored for a viewer.
        banner: ?[]const u8 = null,
        /// The pane's background tint (T3589; win32's T3176), put back
        /// whether the pane re-attaches or opens fresh. It waits for the
        /// core surface like any early `--color`. Ignored for a viewer.
        tint: ?color_math.Rgb = null,
    };

    /// The restore the NEXT `Surface.new` adopts (T3397), set by the session
    /// restore right before it builds a pane through the ordinary window /
    /// tab / split paths, so none of them needs a restore parameter (win32's
    /// `pending_surface_overrides`). GTK main thread only; `new` clears it.
    pub var pending_restore: ?Restore = null;

    /// The adopted popup viewer the NEXT viewer `Surface.new` hosts instead
    /// of making its own (T3447), set by `viewerAdoptPopup` right before it
    /// opens the window - the same handoff shape as `pending_restore`. GTK
    /// main thread only; `new` clears it.
    pub var pending_popup: ?*Viewer = null;

    pub const properties = struct {
        /// This property is set to true when the bell is ringing. Note that
        /// this property will only emit a changed signal when there is a
        /// full state change. If a bell is ringing and another bell event
        /// comes through, the change notification will NOT be emitted.
        ///
        /// If you need to know every scenario the bell is triggered,
        /// listen to the `bell` signal instead.
        pub const @"bell-ringing" = struct {
            pub const name = "bell-ringing";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                bool,
                .{
                    .default = false,
                    .accessor = C.privateShallowFieldAccessor("bell_ringing"),
                },
            );
        };

        pub const config = struct {
            pub const name = "config";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                ?*Config,
                .{
                    .accessor = C.privateObjFieldAccessor("config"),
                },
            );
        };

        pub const @"child-exited" = struct {
            pub const name = "child-exited";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                bool,
                .{
                    .default = false,
                    .accessor = gobject.ext.privateFieldAccessor(
                        Self,
                        Private,
                        &Private.offset,
                        "child_exited",
                    ),
                },
            );
        };

        pub const @"default-size" = struct {
            pub const name = "default-size";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                ?*Size,
                .{
                    .accessor = C.privateBoxedFieldAccessor("default_size"),
                },
            );
        };

        pub const @"error" = struct {
            pub const name = "error";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                bool,
                .{
                    .default = false,
                    .accessor = gobject.ext.privateFieldAccessor(
                        Self,
                        Private,
                        &Private.offset,
                        "error",
                    ),
                },
            );
        };

        pub const @"font-size-request" = struct {
            pub const name = "font-size-request";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                ?*font.face.DesiredSize,
                .{
                    .accessor = C.privateBoxedFieldAccessor("font_size_request"),
                },
            );
        };

        pub const focused = struct {
            pub const name = "focused";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                bool,
                .{
                    .default = false,
                    .accessor = gobject.ext.privateFieldAccessor(
                        Self,
                        Private,
                        &Private.offset,
                        "focused",
                    ),
                },
            );
        };

        pub const @"min-size" = struct {
            pub const name = "min-size";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                ?*Size,
                .{
                    .accessor = C.privateBoxedFieldAccessor("min_size"),
                },
            );
        };

        pub const @"mouse-hidden" = struct {
            pub const name = "mouse-hidden";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                bool,
                .{
                    .default = false,
                    .accessor = gobject.ext.typedAccessor(
                        Self,
                        bool,
                        .{
                            .getter = getMouseHidden,
                            .setter = setMouseHidden,
                        },
                    ),
                },
            );
        };

        pub const @"mouse-shape" = struct {
            pub const name = "mouse-shape";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                terminal.MouseShape,
                .{
                    .default = .text,
                    .accessor = gobject.ext.typedAccessor(
                        Self,
                        terminal.MouseShape,
                        .{
                            .getter = getMouseShape,
                            .setter = setMouseShape,
                        },
                    ),
                },
            );
        };

        pub const @"mouse-hover-url" = struct {
            pub const name = "mouse-hover-url";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                ?[:0]const u8,
                .{
                    .default = null,
                    .accessor = C.privateStringFieldAccessor("mouse_hover_url"),
                },
            );
        };

        pub const pwd = struct {
            pub const name = "pwd";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                ?[:0]const u8,
                .{
                    .default = null,
                    .accessor = C.privateStringFieldAccessor("pwd"),
                },
            );
        };

        pub const title = struct {
            pub const name = "title";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                ?[:0]const u8,
                .{
                    .default = null,
                    .accessor = C.privateStringFieldAccessor("title"),
                },
            );
        };

        pub const @"title-override" = struct {
            pub const name = "title-override";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                ?[:0]const u8,
                .{
                    .default = null,
                    .accessor = C.privateStringFieldAccessor("title_override"),
                },
            );
        };

        pub const zoom = struct {
            pub const name = "zoom";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                bool,
                .{
                    .default = false,
                    .accessor = gobject.ext.privateFieldAccessor(
                        Self,
                        Private,
                        &Private.offset,
                        "zoom",
                    ),
                },
            );
        };

        pub const @"is-split" = struct {
            pub const name = "is-split";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                bool,
                .{
                    .default = false,
                    .accessor = gobject.ext.privateFieldAccessor(
                        Self,
                        Private,
                        &Private.offset,
                        "is_split",
                    ),
                },
            );
        };

        pub const hadjustment = struct {
            pub const name = "hadjustment";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                ?*gtk.Adjustment,
                .{
                    .accessor = .{
                        .getter = getHAdjustmentValue,
                        .setter = setHAdjustmentValue,
                    },
                },
            );
        };

        pub const vadjustment = struct {
            pub const name = "vadjustment";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                ?*gtk.Adjustment,
                .{
                    .accessor = .{
                        .getter = getVAdjustmentValue,
                        .setter = setVAdjustmentValue,
                    },
                },
            );
        };

        pub const @"hscroll-policy" = struct {
            pub const name = "hscroll-policy";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                gtk.ScrollablePolicy,
                .{
                    .default = .natural,
                    .accessor = C.privateShallowFieldAccessor("hscroll_policy"),
                },
            );
        };

        pub const @"vscroll-policy" = struct {
            pub const name = "vscroll-policy";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                gtk.ScrollablePolicy,
                .{
                    .default = .natural,
                    .accessor = C.privateShallowFieldAccessor("vscroll_policy"),
                },
            );
        };

        pub const @"key-sequence" = struct {
            pub const name = "key-sequence";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                ?*ext.StringList,
                .{
                    .accessor = gobject.ext.typedAccessor(
                        Self,
                        ?*ext.StringList,
                        .{
                            .getter = getKeySequence,
                            .getter_transfer = .full,
                        },
                    ),
                },
            );
        };

        pub const @"key-table" = struct {
            pub const name = "key-table";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                ?*ext.StringList,
                .{
                    .accessor = gobject.ext.typedAccessor(
                        Self,
                        ?*ext.StringList,
                        .{
                            .getter = getKeyTable,
                            .getter_transfer = .full,
                        },
                    ),
                },
            );
        };

        pub const readonly = struct {
            pub const name = "readonly";
            const impl = gobject.ext.defineProperty(
                name,
                Self,
                bool,
                .{
                    .default = false,
                    .accessor = gobject.ext.typedAccessor(
                        Self,
                        bool,
                        .{
                            .getter = getReadonly,
                        },
                    ),
                },
            );
        };
    };

    pub const signals = struct {
        /// Emitted whenever the bell event is received. Unlike the
        /// `bell-ringing` property, this is emitted every time the event
        /// is received and not just on state changes.
        pub const bell = struct {
            pub const name = "bell";
            pub const connect = impl.connect;
            const impl = gobject.ext.defineSignal(
                name,
                Self,
                &.{},
                void,
            );
        };
        /// Emitted whenever the surface would like to be closed for any
        /// reason.
        ///
        /// The surface view does NOT handle its own close confirmation.
        /// If there is a process alive then the boolean parameter will
        /// specify it and the parent widget should handle this request.
        ///
        /// This signal lets the containing widget decide how closure works.
        /// This lets this Surface widget be used as a split, tab, etc.
        /// without it having to be aware of its own semantics.
        pub const @"close-request" = struct {
            pub const name = "close-request";
            pub const connect = impl.connect;
            const impl = gobject.ext.defineSignal(
                name,
                Self,
                &.{},
                void,
            );
        };

        /// Emitted whenever the clipboard has been written.
        pub const @"clipboard-write" = struct {
            pub const name = "clipboard-write";
            pub const connect = impl.connect;
            const impl = gobject.ext.defineSignal(
                name,
                Self,
                &.{
                    apprt.Clipboard,
                    [*:0]const u8,
                },
                void,
            );
        };

        /// Emitted whenever the surface reads the clipboard.
        pub const @"clipboard-read" = struct {
            pub const name = "clipboard-read";
            pub const connect = impl.connect;
            const impl = gobject.ext.defineSignal(
                name,
                Self,
                &.{},
                void,
            );
        };

        /// Emitted after the surface is initialized.
        pub const init = struct {
            pub const name = "init";
            pub const connect = impl.connect;
            const impl = gobject.ext.defineSignal(
                name,
                Self,
                &.{},
                void,
            );
        };

        /// Emitted just prior to the context menu appearing.
        pub const menu = struct {
            pub const name = "menu";
            pub const connect = impl.connect;
            const impl = gobject.ext.defineSignal(
                name,
                Self,
                &.{},
                void,
            );
        };

        /// Emitted when the focus wants to be brought to the top and
        /// focused.
        pub const @"present-request" = struct {
            pub const name = "present-request";
            pub const connect = impl.connect;
            const impl = gobject.ext.defineSignal(
                name,
                Self,
                &.{},
                void,
            );
        };

        /// Emitted when this surface requests its container to toggle its
        /// fullscreen state.
        pub const @"toggle-fullscreen" = struct {
            pub const name = "toggle-fullscreen";
            pub const connect = impl.connect;
            const impl = gobject.ext.defineSignal(
                name,
                Self,
                &.{},
                void,
            );
        };

        /// Emitted when this surface requests its container to toggle its
        /// maximized state.
        pub const @"toggle-maximize" = struct {
            pub const name = "toggle-maximize";
            pub const connect = impl.connect;
            const impl = gobject.ext.defineSignal(
                name,
                Self,
                &.{},
                void,
            );
        };
    };

    const Private = struct {
        /// The configuration that this surface is using.
        config: ?*Config = null,

        /// Ghoztty's stable pane id (T3335): baked into the pane as
        /// `$GHOZTTY_PANE_ID` and reported as the `+list` leaf `id`, the
        /// contract docs/claude/cli.md names for every platform.
        pane_id: pane_id_mod.Buf = undefined,

        /// Whether the core was last told this pane can be seen (T3571): a
        /// pane nobody can see skips building its frames and catches up
        /// once when it shows. The core starts out assuming it is seen.
        seen: bool = true,

        /// A frame release the render thread asked for is waiting on the
        /// main loop (T3645, `queueFrameRelease`). Set from the render
        /// thread, cleared on the main thread.
        frame_release_queued: std.atomic.Value(bool) = .init(false),

        /// The default size for a window that embeds this surface.
        default_size: ?*Size = null,

        /// The minimum size for this surface. Embedders enforce this,
        /// not the surface itself.
        min_size: ?*Size = null,

        /// The requested font size. This only applies to initialization
        /// and has no effect later.
        font_size_request: ?*font.face.DesiredSize = null,

        /// The mouse shape to show for the surface.
        mouse_shape: terminal.MouseShape = .default,

        /// Whether the mouse should be hidden or not as requested externally.
        mouse_hidden: bool = false,

        /// The URL that the mouse is currently hovering over.
        mouse_hover_url: ?[:0]const u8 = null,

        /// The current working directory. This has to be reported externally,
        /// usually by shell integration which then talks to libghostty
        /// which triggers this property.
        ///
        /// If this is set prior to initialization then the surface will
        /// start in this pwd. If it is set after, it has no impact on the
        /// core surface.
        pwd: ?[:0]const u8 = null,

        /// The title of this surface, if any has been set.
        title: ?[:0]const u8 = null,

        /// The manually overridden title of this surface from `promptTitle`.
        title_override: ?[:0]const u8 = null,

        /// The current focus state of the terminal based on the
        /// focus events.
        focused: bool = true,

        /// Whether this surface is "zoomed" or not. A zoomed surface
        /// shows up taking the full bounds of a split view.
        zoom: bool = false,

        /// The GLAarea that renders the actual surface. This is a binding
        /// to the template so it doesn't have to be unrefed manually.
        gl_area: *gtk.GLArea,

        /// The labels for the left/right sides of the URL hover tooltip.
        url_left: *gtk.Label,
        url_right: *gtk.Label,

        /// The resize overlay
        resize_overlay: *ResizeOverlay,

        /// The search overlay
        search_overlay: *SearchOverlay,

        /// The key state overlay
        key_state_overlay: *KeyStateOverlay,

        /// The apprt Surface.
        rt_surface: ApprtSurface = undefined,

        /// The core surface backing this GTK surface. This starts out
        /// null because it can't be initialized until there is an available
        /// GLArea that is realized.
        //
        // NOTE(mitchellh): This is a limitation we should definitely remove
        // at some point by modifying our OpenGL renderer for GTK to
        // start in an unrealized state. There are other benefits to being
        // able to initialize the surface early so we should aim for that,
        // eventually.
        core_surface: ?*CoreSurface = null,

        /// Cached metrics for libghostty callbacks
        size: apprt.SurfaceSize,
        /// How many times the terminal's size has changed (T3625): the
        /// `pane-stack` seam reports it, so a glide can be shown to resize
        /// each terminal once, after the motion.
        size_changes: u32 = 0,
        /// What this pane's draws and resizes cost (T3792): the debug
        /// `pane-seen` seam's `draw` block.
        draw_stats: draw_stats.DrawStats = .{},
        cursor_pos: apprt.CursorPos,

        /// Various input method state. All related to key input.
        in_keyevent: IMKeyEvent = .false,
        im_context: *gtk.IMMulticontext,
        im_composing: bool = false,
        im_buf: [128]u8 = undefined,
        im_len: u7 = 0,

        /// True when we have a precision scroll in progress
        precision_scroll: bool = false,

        /// True when the child has exited.
        child_exited: bool = false,

        // Progress bar
        progress_bar_timer: ?c_uint = null,

        /// The last OSC 9;4 report while it is live (T3824), whatever
        /// `progress-style` says about drawing the bar: what makes the pane
        /// busy in the sidebar (`pane_busy.isWorking`). Null once removed or
        /// lapsed; `busy_report_timer` lapses it 15 s after the last one.
        busy_report: ?pane_busy.Report = null,
        busy_report_timer: ?c_uint = null,

        // True while the bell is ringing. This will be set to false (after
        // true) under various scenarios, but can also manually be set to
        // false by a parent widget.
        bell_ringing: bool = false,

        /// True if this surface is in an error state. This is currently
        /// a simple boolean with no additional information on WHAT the
        /// error state is, because we don't yet need it or use it. For now,
        /// if this is true, then it means the terminal is non-functional.
        @"error": bool = false,

        /// The source that handles setting our child property.
        idle_rechild: ?c_uint = null,

        /// A weak reference to an inspector window.
        inspector: ?*InspectorWindow = null,

        // True if the current surface is a split, this is used to apply
        // unfocused-split-* options
        is_split: bool = false,

        action_group: ?*gio.SimpleActionGroup = null,

        // Gtk.Scrollable interface adjustments
        hadj: ?*gtk.Adjustment = null,
        vadj: ?*gtk.Adjustment = null,
        hscroll_policy: gtk.ScrollablePolicy = .natural,
        vscroll_policy: gtk.ScrollablePolicy = .natural,
        vadj_signal_group: ?*gobject.SignalGroup = null,

        // Key state tracking for key sequences and tables
        key_sequence: std.ArrayListUnmanaged([:0]const u8) = .empty,
        key_tables: std.ArrayListUnmanaged([:0]const u8) = .empty,

        // Template binds
        child_exited_overlay: *ChildExited,
        context_menu: *gtk.PopoverMenu,
        drop_target: *gtk.DropTarget,
        progress_bar_overlay: *gtk.ProgressBar,
        error_page: *adw.StatusPage,
        terminal_page: *gtk.Overlay,

        /// The context for this surface (window, tab, or split)
        context: apprt.surface.NewSurfaceContext = .window,

        /// Whether primary paste (middle-click paste) is enabled.
        gtk_enable_primary_paste: bool = true,

        /// True when a left mouse down was consumed purely for a focus change,
        /// and the matching left mouse release should also be suppressed.
        suppress_left_mouse_release: bool = false,

        /// How much pending horizontal scroll do we have?
        pending_horizontal_scroll: f64 = 0.0,

        /// Timer to reset the amount of horizontal scroll if the user
        /// stops scrolling.
        pending_horizontal_scroll_reset: ?c_uint = null,

        overrides: struct {
            command: ?configpkg.Command = null,
            working_directory: ?[:0]const u8 = null,
            /// `KEY=VALUE` entries baked into the pane's environment (T3370:
            /// `+new-window`/`+split` `--env`, `GHOZTTY_PANE_NAME`,
            /// `GHOZTTY_WINDOW_NAME`). Owned.
            env: []const []const u8 = &.{},

            pub const none: @This() = .{};
        } = .none,

        /// The IPC name `+split --name` / `+new-window --name` gave this pane
        /// (T3370), or null: an unnamed pane answers to its id only. Names
        /// belong to the window the pane is in (T2250). Owned.
        ipc_name: ?[]u8 = null,

        /// The agent session this pane re-ATTACHes to and the screen it
        /// paints meanwhile (T3397), from `pending_restore`. Owned.
        restore_session_id: ?[]u8 = null,
        restore_snapshot: ?[]u8 = null,
        restore_offset: u64 = 0,

        /// Set when in-place agent recovery replaced this pane (T3400): its
        /// teardown DETACHes rather than ending the session the replacement
        /// re-attached.
        spare_session: bool = false,

        /// The user answered **Disconnect** for this remote pane (T3563,
        /// Mac `SessionDetachPin`): every later CLOSE-on-free marking is
        /// refused, so its teardown DETACHes and the remote session keeps
        /// running. Released when an undo puts the pane back.
        detach_pin: disconnect_offer.DetachPin = .{},

        /// The remote machine this pane's shell runs on (T3597): a
        /// `+new-remote-window` window's pane, or a split of one. Holds one
        /// reference, dropped in finalize after the core surface let go of
        /// the connection. Null: a local pane.
        remote_link: ?*RemoteLink.Link = null,
        /// The REMOTE-native values this pane's OPEN carries: cwd and shell
        /// ON THE REMOTE MACHINE, and a command for its shell to run. Never
        /// the local config's. Owned.
        remote_working_directory: ?[]u8 = null,
        remote_shell: ?[]u8 = null,
        remote_command: ?[]u8 = null,

        /// The viewer this pane shows INSTEAD of a terminal (T3411), or null
        /// for a terminal pane. A viewer pane is an ordinary Surface in the
        /// split tree - it splits, resizes, focuses, zooms and closes through
        /// the same code - whose GL area is hidden and never realized, so its
        /// core surface (and pty) is never created. Owned by its web view,
        /// which is a child of this widget; cleared in dispose.
        viewer: ?*Viewer = null,

        /// The sticky pane banner (T3339), created on the first banner this
        /// pane is given. Its box lives in the widget tree; the struct is
        /// freed in finalize.
        banner: ?*PaneBanner = null,

        /// The rearrange-mode header (T3564), created the first time this
        /// pane's window enters the mode. Its box lives in the widget tree,
        /// above the banner; the struct is freed with the banner's.
        rearrange_header: ?*PaneDrag.Header = null,

        /// The hover grab handle at the pane's top edge (T3709), made with
        /// the surface. Its picture lives on `terminal_page`; the struct is
        /// freed with the header's.
        grab_handle: ?*PaneGrabHandle.Handle = null,

        /// Set when a restore put this pane's banner back (T3560): the
        /// backend is told its banner slot is taken, so the
        /// session-interrupted notice keeps to the scrollback instead of
        /// replacing the pane's own banner (win32's T422).
        banner_restored: bool = false,
        /// Built by a session restore (T3594), whether it re-attaches or
        /// opens fresh. Such a pane never takes this launch's `-e`
        /// (`initial-command`): that command belongs to the window the
        /// launch opens for it, not to whatever pane happens to realize
        /// first (core hands it to `app.first`).
        restored: bool = false,

        /// The banner link a right-click last opened the link menu on
        /// (T3561), as the banner wrote it: what the menu's rows act on.
        /// Owned (c allocator).
        banner_menu_target: ?[:0]u8 = null,

        /// The activity state `+set-state` / OSC 7777 last gave this pane
        /// (T3339): `+list` reports it as `state`.
        activity_state: terminal.osc.Command.ActivityState = .idle,

        /// The pane's background tint (T67 on GTK, T3382): `+new-window
        /// --color`, `--split-color`, `+split --color`, or the tint a split
        /// inherited from its parent. Applied to the terminal as soon as
        /// the core surface exists; `+list` reports it as `background_tint`.
        background_tint: ?color_math.Rgb = null,

        /// The background a program set at runtime (OSC 11, or OSC 111's
        /// reset), from the core's `color_change` action (T3719). A glass
        /// sheet is tinted with it, since the renderer draws no background
        /// on glass. A later `applyBackgroundTint` clears it.
        runtime_background: ?color_math.Rgb = null,

        /// The pane sidebar's hover tint on this pane (T3823): its fade,
        /// its colour (the pane's hue), and the frame callback that steps
        /// the fade (0: none running).
        hover_tint: pane_hover_tint.Fade = .{},
        hover_tint_rgb: color_math.Rgb = .{ .r = 0, .g = 0, .b = 0 },
        hover_tint_tick: c_uint = 0,

        pub var offset: c_int = 0;
    };

    pub fn new(overrides: struct {
        command: ?configpkg.Command = null,
        working_directory: ?[:0]const u8 = null,
        title: ?[:0]const u8 = null,
        env: []const []const u8 = &.{},
        /// Open a VIEWER pane on this location instead of a terminal
        /// (`--view`, T3411). Already resolved; command and env are
        /// ignored, since a viewer has no shell. The cwd is kept: it is the
        /// repository a `git-diff:` / `git-status:` view diffs (T3417).
        view: ?[:0]const u8 = null,

        pub const none: @This() = .{};
    }) *Self {
        const self = gobject.ext.newInstance(Self, .{
            .@"title-override" = overrides.title,
        });
        const alloc = Application.default().allocator();
        const priv: *Private = self.private();
        const restore = pending_restore;
        pending_restore = null;
        const popup = pending_popup;
        pending_popup = null;
        if (overrides.view) |location| {
            // A restored viewer (T3420) keeps its pane id, its Home and its
            // origin directory; re-opening its location IS its restore.
            const wd: ?[]const u8 = overrides.working_directory orelse
                if (restore) |r| r.working_directory else null;
            if (restore) |r| self.adoptPaneId(r.pane_id);
            self.attachViewer(location, wd, popup);
            if (restore) |r| if (r.viewer_home) |home| {
                if (priv.viewer) |v| v.setHomeLocation(home);
            };
            return self;
        }
        priv.overrides = .{
            .command = if (overrides.command) |c| c.clone(alloc) catch null else null,
            .working_directory = if (overrides.working_directory) |wd| alloc.dupeZ(u8, wd) catch null else null,
            .env = dupeEnv(alloc, overrides.env) catch &.{},
        };
        // T3597: the first pane of a remote window rides its link.
        if (RemoteLink.pending_open) |o| {
            RemoteLink.pending_open = null;
            self.adoptRemote(o);
        }
        if (restore) |r| self.adoptRestore(alloc, r);
        if (restore != null) priv.restored = true;
        // T3589: the restored tint, held until the core surface exists.
        if (restore) |r| if (r.tint) |rgb| self.applyBackgroundTint(rgb);
        // After the pane id: the card and its test dump name the pane.
        if (restore) |r| if (r.banner) |b| if (b.len > 0) {
            self.setPaneBanner(b);
            priv.banner_restored = priv.banner != null;
        };
        return self;
    }

    /// Ride a remote machine's link (T3597): take a reference and copy the
    /// REMOTE-native values the OPEN carries. Before the core surface exists
    /// (`remoteBackend` is read when it is built); a pane that already rides
    /// one keeps it.
    pub fn adoptRemote(self: *Self, o: RemoteLink.Open) void {
        const priv = self.private();
        if (priv.remote_link != null or priv.core_surface != null or priv.viewer != null) return;
        if (o.link.retired) return;
        const alloc = Application.default().allocator();
        o.link.ref();
        priv.remote_link = o.link;
        // T3675: the link's reconnect ladder watches from its first pane on.
        RemoteReconnect.watch(o.link);
        priv.remote_working_directory = if (o.working_directory) |v| alloc.dupe(u8, v) catch null else null;
        priv.remote_shell = if (o.shell) |v| alloc.dupe(u8, v) catch null else null;
        priv.remote_command = if (o.command) |v| alloc.dupe(u8, v) catch null else null;
        // T3671: a relay window brought back at launch re-ATTACHes the far
        // session its first pane held (`remoteBackend` hands it over).
        if (o.session_id) |sid| if (priv.restore_session_id == null) {
            priv.restore_session_id = alloc.dupe(u8, sid) catch null;
        };
    }

    /// The remote machine link this pane rides, or null for a local pane
    /// (T3597).
    pub fn remoteLink(self: *Self) ?*RemoteLink.Link {
        return self.private().remote_link;
    }

    /// The REMOTE shell and cwd this pane's OPEN asked for (T3675): what a
    /// reconnect's fresh shell in the same slot asks for again. Borrowed.
    pub fn remoteOpenValues(self: *Self) struct { shell: ?[]const u8, working_directory: ?[]const u8 } {
        const priv = self.private();
        return .{ .shell = priv.remote_shell, .working_directory = priv.remote_working_directory };
    }

    /// Take on a recorded pane (T3397): its pane id, and either the session
    /// to ATTACH (plus its snapshot) or, with none, the directory a fresh
    /// shell starts in. A recorded id that is not a well-formed pane id
    /// leaves the fresh one `init` minted.
    fn adoptRestore(self: *Self, alloc: Allocator, r: Restore) void {
        const priv = self.private();
        self.adoptPaneId(r.pane_id);
        if (r.session_id) |sid| {
            priv.restore_session_id = alloc.dupe(u8, sid) catch null;
            if (r.snapshot) |snap| if (r.snapshot_offset > 0) {
                priv.restore_snapshot = alloc.dupe(u8, snap) catch null;
                if (priv.restore_snapshot != null) priv.restore_offset = r.snapshot_offset;
            };
        } else if (r.working_directory) |wd| {
            if (priv.overrides.working_directory == null and wd.len > 0)
                priv.overrides.working_directory = alloc.dupeZ(u8, wd) catch null;
        }
    }

    /// Take on a recorded pane id; one that is not well-formed leaves the
    /// fresh id `init` minted.
    fn adoptPaneId(self: *Self, recorded: ?[]const u8) void {
        const id = recorded orelse return;
        if (id.len == pane_id_mod.len and pane_id_mod.isValid(id)) @memcpy(&self.private().pane_id, id);
    }

    /// The title pinned on this pane (`--title`, the title prompt), or null
    /// while it shows what its program reports (T3397 records it).
    pub fn titleOverride(self: *Self) ?[]const u8 {
        return self.private().title_override;
    }

    /// The agent session this pane holds (T3397): the live one, else the one
    /// a restore handed it that has not attached yet - a restored pane in a
    /// tab nobody has shown has no core surface, and recording it as
    /// session-less would throw its session away at the next save. Null for
    /// an exec pane or a viewer. Borrowed: use it now.
    /// The agent connection this pane's shell rides, or null for an exec
    /// pane, a viewer, or a pane whose core is not built yet (T3400).
    pub fn agentConnection(self: *Self) ?*const @import("../../../remote/connection.zig").Connection {
        const c = self.core() orelse return null;
        return switch (c.io.backend) {
            .remote => |*r| r.conn,
            else => null,
        };
    }

    /// Mark this pane as replaced by in-place recovery (T3400); see
    /// `Private.spare_session`.
    pub fn spareSession(self: *Self) void {
        self.private().spare_session = true;
    }

    /// Record a Disconnect (T3563): this pane's session outlives its close.
    pub fn pinDetach(self: *Self) void {
        self.private().detach_pin.pin();
    }

    /// The pane is live in a tree again (an undone close), so a LATER close
    /// is a close like any other.
    pub fn clearDetachPin(self: *Self) void {
        self.private().detach_pin.clear();
    }

    /// Mark the core surface CLOSE-on-free - its agent session ends with it -
    /// unless a Disconnect pinned it. The one place a GTK close marks it.
    pub fn markSessionClose(self: *Self) void {
        const priv = self.private();
        if (priv.spare_session) return;
        const core_surface = priv.core_surface orelse return;
        if (priv.detach_pin.resolve(true)) |intent| core_surface.setSessionCloseIntent(intent);
    }

    /// What a Disconnect would spare in this pane (T3563): add it to `offer`
    /// when its shell runs on a remote machine.
    pub fn addDisconnectOffer(self: *Self, offer: *disconnect_offer.Offer) void {
        const priv = self.private();
        const link = priv.remote_link orelse return;
        const core_surface = priv.core_surface;
        offer.add(.{
            .has_surface = core_surface != null,
            .process_exited = self.hasChildExited(),
            .confirm_close_enabled = if (core_surface) |c| c.config.confirm_close_surface != .false else true,
        }, link.machine.displayName());
    }

    pub fn agentSessionId(self: *Self) ?[]const u8 {
        if (self.core()) |c| if (c.remoteSessionId()) |id| return id;
        return self.private().restore_session_id;
    }

    /// The screen snapshot a restore handed this pane that it has not
    /// attached with yet, and its offset (T3397): carried forward by a save
    /// that finds the pane still waiting, like its session id.
    pub fn pendingRestoreSnapshot(self: *Self) ?struct { data: []const u8, offset: u64 } {
        if (self.core() != null) return null;
        const priv = self.private();
        const data = priv.restore_snapshot orelse return null;
        return .{ .data = data, .offset = priv.restore_offset };
    }

    /// Make this surface a viewer pane on `location` (T3411): the web view
    /// goes where the GL area was and the GL area is hidden, so it is never
    /// realized and no core surface or pty ever starts. Everything that
    /// speaks to the core already tolerates its absence (it is the state
    /// every surface is in before its first resize).
    fn attachViewer(self: *Self, location: []const u8, working_directory: ?[]const u8, adopted: ?*Viewer) void {
        const priv = self.private();
        // An adopted popup (T3447) arrives already made and loading.
        const viewer = adopted orelse Viewer.create(std.heap.c_allocator, location) catch |err| {
            // OOM, or an AppImage's WebKit link that is not ours
            // (`error.WebKitLinkRefused`, T3800: no web process may start,
            // so no card can render). There is nothing to show, so say so
            // where the terminal would have been rather than start a shell
            // nobody asked for.
            log.warn("viewer pane: create failed err={} location={s}", .{ err, location });
            self.setError(true);
            return;
        };
        priv.viewer = viewer;
        // Before the template finishes loading, so a diff's first listing
        // already knows its repository.
        viewer.setOriginDirectory(working_directory);
        // The surface's own id buffer: a restore that adopts a saved id
        // rewrites it in place, so the borrow stays current (T3544).
        viewer.pane_id = self.paneId();
        // Our own pages go see-through over a glass pane's sheet (T3622).
        viewer.setOnGlass(self.isOnGlass(), self.sheetBackground());

        const gl = priv.gl_area.as(gtk.Widget);
        gl.setVisible(0);
        const web: *gtk.Widget = @ptrCast(@alignCast(viewer.widget()));
        web.setHexpand(1);
        web.setVexpand(1);
        if (gl.getParent()) |parent| {
            if (gobject.ext.cast(gtk.Box, parent)) |box| {
                box.prepend(web);
                // A rearrange header stays on top (T3564).
                if (priv.rearrange_header) |h| wk.gtk_box_reorder_child_after(@ptrCast(box), h.box, null);
            }
        }

        viewer.owner = self;
        viewer.on_location_changed = &viewerLocationChanged;
        viewer.on_open_split = &viewerOpenSplit;
        viewer.on_open_window = &viewerOpenWindow;
        viewer.on_focus_link = &viewerFocusLink;
        viewer.on_app_chord = &viewerAppChord;
        viewer.on_adopt_popup = &viewerAdoptPopup;
        viewer.on_close_requested = &viewerCloseRequested;
        self.syncViewerTitle(viewer);
        log.info("viewer pane: opened mode={s} location={s} pane={s}", .{ @tagName(viewer.mode), location, self.paneId() });
    }

    /// The pane is titled by what it shows NOW (T3412): a link, a typed
    /// address or Back moves it, and the tab follows.
    fn viewerLocationChanged(viewer: *Viewer) void {
        const self: *Self = @ptrCast(@alignCast(viewer.owner orelse return));
        self.syncViewerTitle(viewer);
    }

    /// A link in this viewer pane opens another viewer beside it (T3415;
    /// Mac `openViewerSplit`): a split to the RIGHT that leaves the caret
    /// where it was (T3748).
    fn viewerOpenSplit(viewer: *Viewer, location: []const u8) void {
        const self: *Self = @ptrCast(@alignCast(viewer.owner orelse return));
        self.openViewerSplit(location);
    }

    /// A viewer split to the right of this pane (a viewer link, or a
    /// Ctrl-clicked banner link, T3339). It is a side pane, so it never
    /// takes the caret: the pane the link was clicked in keeps it, and the
    /// new pane is featured so it comes on show even in a full row (T3748;
    /// Mac `newViewerSplit` -> `moveFocusTo: nil` + `paneStackState.feature`,
    /// and `backgroundSplitAnchor` beside a minimized strip).
    fn openViewerSplit(self: *Self, location: []const u8) void {
        const tab = ext.getAncestor(Tab, self.as(gtk.Widget)) orelse {
            log.warn("viewer link: the pane is in no tab; nothing to split for {s}", .{location});
            return;
        };
        const alloc = Application.default().allocator();
        const loc = alloc.dupeZ(u8, location) catch return;
        defer alloc.free(loc);
        _ = tab.getSplitTree().newSplitAt(.right, self, .{ .view = loc, .at = self, .focus = false }) catch |err| {
            log.warn("viewer link: split failed err={} location={s}", .{ err, location });
            return;
        };
        log.info("viewer link: opened a viewer split for {s}", .{location});
    }

    /// A link that asked for a surface of its own: a new one-pane viewer
    /// window (T3415; banner_link's Ctrl+Shift).
    fn viewerOpenWindow(_: *Viewer, location: []const u8) void {
        openViewerWindow(location);
    }

    /// A popup this pane's page opened that stays in Ghoztty (T3447; Mac's
    /// `createWebViewWith`, win32's `adoptPopup`): a one-pane viewer window
    /// whose pane IS the popup's web view, at the size the page asked for.
    /// It comes up in front: the page asked for it in answer to the user.
    fn viewerAdoptPopup(popup: *Viewer, size: ?Viewer.PopupSize) void {
        const app = Application.default();
        const alloc = app.allocator();
        const loc = alloc.dupeZ(u8, popup.currentLocation()) catch return;
        defer alloc.free(loc);
        const wd: ?[:0]u8 = if (popup.originDirectory()) |d| alloc.dupeZ(u8, d) catch null else null;
        defer if (wd) |d| alloc.free(d);
        pending_popup = popup;
        defer pending_popup = null;
        _ = app.newViewerWindowSized(loc, wd, if (size) |s| .{ .w = s.w, .h = s.h } else null);
        log.info("viewer popup: opened a window for {s}", .{popup.currentLocation()});
    }

    /// The page in this pane called `window.close()` (T3447): the pane goes,
    /// and with it the window when it was the only pane.
    fn viewerCloseRequested(viewer: *Viewer) void {
        const self: *Self = @ptrCast(@alignCast(viewer.owner orelse return));
        log.info("viewer popup: the page closed its pane {s}", .{self.paneId()});
        self.close();
    }

    fn openViewerWindow(location: []const u8) void {
        const app = Application.default();
        const loc = app.allocator().dupeZ(u8, location) catch return;
        defer app.allocator().free(loc);
        // A link the user clicked: it opens in front.
        _ = app.newWindowForIpc(null, null, &.{}, loc, true);
        log.info("viewer link: opened a viewer window for {s}", .{location});
    }

    /// A key press this viewer pane did not claim, offered to the app's
    /// keybindings (T3430): built into the event a terminal would have
    /// produced - the physical key from the hardware code, the way
    /// `keyEvent` resolves it, else from the keyval - and handed to the
    /// app, which decides whether a viewer may perform it.
    fn viewerAppChord(viewer: *Viewer, keyval: u32, keycode: u32, state: u32) bool {
        const self: *Self = @ptrCast(@alignCast(viewer.owner orelse return false));
        const lower = gdk.keyvalToLower(keyval);
        const physical: input.Key = physical: {
            const remapped = gtk_key.keyFromKeyval(lower);
            if (keycode != 0) {
                const w3c: input.Key = for (input.keycodes.entries) |entry| {
                    if (entry.native == keycode) break entry.key;
                } else .unidentified;
                if (remapped) |r| if (w3c.shouldBeRemappable() or r.shouldBeRemappable()) break :physical r;
                if (w3c != .unidentified) break :physical w3c;
            }
            break :physical remapped orelse .unidentified;
        };
        const unshifted = std.math.cast(u21, gdk.keyvalToUnicode(lower)) orelse 0;
        const event = viewer_chrome.keyEventFor(
            physical,
            unshifted,
            viewer_chrome.modsFromGdk(state),
        ) orelse return false;
        return Application.default().viewerChord(self, event);
    }

    /// A `ghoztty://` link in this viewer pane (T3415, T695).
    fn viewerFocusLink(viewer: *Viewer, url: []const u8) void {
        const self: *Self = @ptrCast(@alignCast(viewer.owner orelse return));
        IpcHandlers.focusLink(Application.default(), url, self.paneId());
    }

    fn syncViewerTitle(self: *Self, viewer: *Viewer) void {
        const t = viewer.paneTitle();
        var buf: [512]u8 = undefined;
        const tz = std.fmt.bufPrintZ(&buf, "{s}", .{t[0..@min(t.len, buf.len - 1)]}) catch "viewer";
        self.setTitle(tz);
    }

    /// The viewer this pane shows, or null for a terminal pane (T3411).
    pub fn getViewer(self: *Self) ?*Viewer {
        return self.private().viewer;
    }

    pub fn isViewer(self: *Self) bool {
        return self.private().viewer != null;
    }

    // ---- The pane banner (T3339) ------------------------------------------

    /// The banner card itself, or null when this pane never had one (the
    /// `pane-banner` test seam, T3559).
    pub fn paneBannerCard(self: *Self) ?*PaneBanner {
        return self.private().banner;
    }

    /// The pane's banner source, or null when it has none (`+list`'s
    /// `banner` field).
    pub fn getPaneBanner(self: *Self) ?[]const u8 {
        const b = self.private().banner orelse return null;
        return b.getText();
    }

    /// Set the pane's sticky banner, or with null / "" clear it (`+set-banner`,
    /// OSC 7778). A viewer pane has no banner; the IPC verb refuses it before
    /// this is reached, and an OSC cannot come from a pane with no pty.
    pub fn setPaneBanner(self: *Self, text: ?[]const u8) void {
        const priv = self.private();
        if (priv.viewer != null) return;
        const banner = priv.banner orelse blk: {
            if (text == null or text.?.len == 0) return;
            break :blk self.createBanner() orelse return;
        };
        self.syncBannerPaths(banner);
        banner.setText(text);
        // A banner's title names the pane's row in the sidebar (T3557).
        if (ext.getAncestor(Window, self.as(gtk.Widget))) |window| window.queueSidebarRefresh();
        // ... and its strip, when the pane is minimized (T3629).
        if (ext.getAncestor(SplitTree, self.as(gtk.Widget))) |tree| tree.relabelStrip(self);
    }

    pub fn getActivityState(self: *Self) terminal.osc.Command.ActivityState {
        return self.private().activity_state;
    }

    /// Both roads land here (`+set-state` and OSC 7777): the window shows
    /// the most urgent state of its panes in its title and on its tabs
    /// (T3561).
    pub fn setActivityState(self: *Self, state: terminal.osc.Command.ActivityState) void {
        const priv = self.private();
        if (priv.activity_state == state) return;
        const was = self.isWorking();
        priv.activity_state = state;
        if (ext.getAncestor(Window, self.as(gtk.Widget))) |window| window.syncActivity();
        if (self.isWorking() != was) self.busyChanged();
    }

    /// Working, as the pane sidebar's sheen reads it (T3824; Mac
    /// `PaneView.isWorking`): the activity state says busy, or a live OSC
    /// 9;4 report says anything but remove.
    pub fn isWorking(self: *Self) bool {
        const priv = self.private();
        return pane_busy.isWorking(priv.activity_state == .busy, priv.busy_report);
    }

    /// The pane went busy or idle: the sidebars that list it redraw. A
    /// stashed pane is out of its window's widget tree, so every sidebar does.
    fn busyChanged(self: *Self) void {
        log.info("pane busy={} pane={s}", .{ self.isWorking(), self.paneId() });
        if (ext.getAncestor(Window, self.as(gtk.Widget))) |window|
            window.queueSidebarRefresh()
        else
            Window.refreshAllSidebars();
    }

    /// Keep (or drop) the report that holds the pane busy, and restart the
    /// 15 s that lapses it (Mac `progressReportTimer`).
    fn noteBusyReport(self: *Self, value: terminal.osc.Command.ProgressReport) void {
        const priv = self.private();
        const was = self.isWorking();
        if (priv.busy_report_timer) |t| {
            _ = glib.Source.remove(t);
            priv.busy_report_timer = null;
        }
        const r = pane_busy.report(@tagName(value.state), value.progress);
        if (r.state == .remove) {
            priv.busy_report = null;
        } else {
            priv.busy_report = r;
            priv.busy_report_timer = glib.timeoutAdd(pane_busy.EXPIRE_MS, busyReportLapsed, self);
        }
        if (self.isWorking() != was) self.busyChanged();
    }

    fn busyReportLapsed(ud: ?*anyopaque) callconv(.c) c_int {
        const self: *Self = @ptrCast(@alignCast(ud.?));
        const priv = self.private();
        priv.busy_report_timer = null;
        const was = self.isWorking();
        priv.busy_report = null;
        if (self.isWorking() != was) self.busyChanged();
        return @intFromBool(glib.SOURCE_REMOVE);
    }

    /// The pane's tint, or null when it shows the configured background.
    pub fn backgroundTint(self: *Self) ?color_math.Rgb {
        return self.private().background_tint;
    }

    /// Tint this pane's background (T67, T3382): the background, a
    /// black/white contrast foreground and the ANSI palette adjusted to
    /// WCAG 4.5:1 against it - the Mac `applyColorScheme` and win32
    /// `Surface.applyBackgroundTint`. A pane whose terminal is not up yet
    /// (a new window's or split's GL area realizes later) keeps the tint and
    /// takes it the moment its core surface is created. A viewer pane has
    /// no terminal and ignores it.
    pub fn applyBackgroundTint(self: *Self, rgb: color_math.Rgb) void {
        const priv = self.private();
        if (priv.viewer != null) return;
        priv.background_tint = rgb;
        // The tint is the newer colour now (T3719): the terminal shows it.
        priv.runtime_background = null;
        if (priv.core_surface) |cs| applyTintToCore(cs, rgb);
        // A glass pane's sheet is this colour (T3622).
        self.as(gtk.Widget).queueDraw();
    }

    /// A program changed the terminal's background (OSC 11 / OSC 111; the
    /// core's `color_change` action, T3719). The renderer already shows it on
    /// a solid card; a glass sheet is drawn here, so it must follow too.
    pub fn setRuntimeBackground(self: *Self, rgb: color_math.Rgb) void {
        self.private().runtime_background = rgb;
        self.as(gtk.Widget).queueDraw();
    }

    // ---- Glass panes (T3622; docs/reference/pane-style.md) ------------------

    /// Whether this pane is a glass sheet now: `macos-pane-glass` in the
    /// elevated style. The renderer then draws no terminal background
    /// (`generic.zig` `pane_glass`), so the sheet below is the background.
    pub fn isOnGlass(_: *Self) bool {
        const config_obj = Application.default().getConfig();
        defer config_obj.unref();
        const cfg = config_obj.get();
        return pane_style.hasGlass(Window.paneStyleOf(cfg), cfg.@"macos-pane-glass");
    }

    /// Follow the window's pane style (a reload can turn glass on or off):
    /// a viewer's own pages go see-through on glass. The split tree calls
    /// this from `syncPaneStyle`.
    pub fn syncGlass(self: *Self) void {
        if (self.private().viewer) |v| v.setOnGlass(self.isOnGlass(), self.sheetBackground());
    }

    /// The terminal's background the sheet is tinted with: a colour a
    /// program set (OSC 11, T3719), else the pane's own `--color` tint, else
    /// the configured background (`pane_style.sheetBackground`).
    fn sheetBackground(self: *Self) color_math.Rgb {
        const priv = self.private();
        const config_obj = Application.default().getConfig();
        defer config_obj.unref();
        const c = config_obj.get().background;
        return pane_style.sheetBackground(priv.runtime_background, priv.background_tint, .{ .r = c.r, .g = c.g, .b = c.b });
    }

    /// The pane's glass sheet (Mac `PaneGlass`): the terminal's background at
    /// `glass_tint` over the desk the split tree drew, thinned to
    /// `glass_banner_tint` under a banner card, which is a pane of glass of
    /// its own. Drawn before the children, inside the card's rounded clip
    /// (the scrolled window's `overflow: hidden`).
    fn snapshotGlassSheet(self: *Self, snap: *wk.GtkSnapshot) void {
        if (!self.isOnGlass()) return;
        const widget = self.as(gtk.Widget);
        const w = widget.getWidth();
        const h = widget.getHeight();
        if (w <= 0 or h <= 0) return;
        const priv = self.private();
        var banner_rect: ?pane_style.Rect = null;
        if (priv.banner) |b| if (wk.gtk_widget_get_visible(b.box) != 0) {
            var r: wk.GrapheneRect = .{};
            if (wk.gtk_widget_compute_bounds(b.box, @ptrCast(widget), &r) != 0)
                banner_rect = .{ .x = r.x, .y = r.y, .w = r.w, .h = r.h };
        };
        const bg = self.sheetBackground();
        const bands = pane_style.sheetBands(.{ .x = 0, .y = 0, .w = @floatFromInt(w), .h = @floatFromInt(h) }, banner_rect);
        const outer = pane_style.sheetColor(bg, false);
        const outer_rgba: wk.GdkRGBA = .{ .red = outer.r, .green = outer.g, .blue = outer.b, .alpha = outer.a };
        for (bands.outer[0..bands.outer_len]) |r| {
            const rect: wk.GrapheneRect = .{ .x = r.x, .y = r.y, .w = r.w, .h = r.h };
            wk.gtk_snapshot_append_color(snap, &outer_rgba, &rect);
        }
        if (bands.banner) |r| {
            const c = pane_style.sheetColor(bg, true);
            const rgba: wk.GdkRGBA = .{ .red = c.r, .green = c.g, .blue = c.b, .alpha = c.a };
            const rect: wk.GrapheneRect = .{ .x = r.x, .y = r.y, .w = r.w, .h = r.h };
            wk.gtk_snapshot_append_color(snap, &rgba, &rect);
        }
    }

    fn snapshot(self: *Self, snap: *gtk.Snapshot) callconv(.c) void {
        self.snapshotGlassSheet(@ptrCast(snap));
        gtk.Widget.virtual_methods.snapshot.call(Class.parent, self.as(Parent), snap);
        self.snapshotHoverTint(@ptrCast(snap));
    }

    // ---- The sidebar's hover tint (T3823; docs/reference/pane-sidebar.md) ---

    /// Tint this pane in `rgb` (its hue) or let the tint go: the pane
    /// sidebar calls this while the pointer is over this pane's row. The
    /// fade runs on this widget's frame clock; a call that changes nothing
    /// starts nothing.
    pub fn setHoverTint(self: *Self, on: bool, rgb: color_math.Rgb) void {
        const priv = self.private();
        if (on) priv.hover_tint_rgb = rgb;
        const widget: *wk.GtkWidget = @ptrCast(self);
        const now = std.time.milliTimestamp();
        if (!priv.hover_tint.retarget(if (on) pane_hover_tint.Fade.on else pane_hover_tint.Fade.off, now)) return;
        // Reduced motion: no fade, the tint is simply there or gone.
        if (wk.adw_get_enable_animations(widget) == 0) priv.hover_tint.t0_ms = now - 1000;
        if (priv.hover_tint_tick == 0)
            priv.hover_tint_tick = wk.gtk_widget_add_tick_callback(widget, &hoverTintTick, self, null);
        self.as(gtk.Widget).queueDraw();
    }

    /// The tint as this pane holds it, for the sidebar seam: whether it is
    /// heading for the tint, the opacity now (0..255) and the colour.
    pub const HoverTintState = struct { on: bool, alpha: u8, rgb: color_math.Rgb };
    pub fn hoverTintState(self: *Self) HoverTintState {
        const priv = self.private();
        return .{
            .on = priv.hover_tint.wanted(),
            .alpha = priv.hover_tint.at(std.time.milliTimestamp()),
            .rgb = priv.hover_tint_rgb,
        };
    }

    fn hoverTintTick(_: *wk.GtkWidget, _: *wk.GdkFrameClock, data: ?*anyopaque) callconv(.c) c_int {
        const self: *Self = @ptrCast(@alignCast(data orelse return 0));
        const priv = self.private();
        self.as(gtk.Widget).queueDraw();
        if (!priv.hover_tint.settled(std.time.milliTimestamp())) return 1;
        priv.hover_tint_tick = 0;
        return 0; // G_SOURCE_REMOVE
    }

    /// The tint over everything the pane draws (Mac `PaneSidebarHoverTint`):
    /// a 10% wash, a 2 px 45% rim inset along the edge, in the pane's own
    /// shape - the card's corners when elevated - at the fade's opacity.
    fn snapshotHoverTint(self: *Self, snap: *wk.GtkSnapshot) void {
        const priv = self.private();
        const alpha = priv.hover_tint.at(std.time.milliTimestamp());
        if (alpha == 0) return;
        const widget = self.as(gtk.Widget);
        const w = widget.getWidth();
        const h = widget.getHeight();
        if (w <= 0 or h <= 0) return;
        const style = style: {
            const config_obj = Application.default().getConfig();
            defer config_obj.unref();
            break :style Window.paneStyleOf(config_obj.get());
        };
        const rect: wk.GrapheneRect = .{ .x = 0, .y = 0, .w = @floatFromInt(w), .h = @floatFromInt(h) };
        var rr: wk.GskRoundedRect = .{};
        _ = wk.gsk_rounded_rect_init_from_rect(&rr, &rect, pane_hover_tint.radius(style));
        const c = priv.hover_tint_rgb;
        const wash = pane_hover_tint.wash(c);
        const rim = pane_hover_tint.rim(c);
        const wash_rgba: wk.GdkRGBA = .{ .red = wash.r, .green = wash.g, .blue = wash.b, .alpha = wash.a };
        const rim_rgba: wk.GdkRGBA = .{ .red = rim.r, .green = rim.g, .blue = rim.b, .alpha = rim.a };
        wk.gtk_snapshot_push_opacity(snap, @as(f64, @floatFromInt(alpha)) / 255.0);
        wk.gtk_snapshot_push_rounded_clip(snap, &rr);
        wk.gtk_snapshot_append_color(snap, &wash_rgba, &rect);
        wk.gtk_snapshot_pop(snap);
        const bw = pane_hover_tint.rim_px;
        wk.gtk_snapshot_append_border(snap, &rr, &.{ bw, bw, bw, bw }, &.{ rim_rgba, rim_rgba, rim_rgba, rim_rgba });
        wk.gtk_snapshot_pop(snap);
    }

    fn applyTintToCore(cs: *CoreSurface, rgb: color_math.Rgb) void {
        {
            // ONE hold for the whole scheme: a frame with the new background
            // and the old foreground is the unreadable flash T150 removed.
            cs.renderer_state.mutex.lock();
            defer cs.renderer_state.mutex.unlock();
            const t = &cs.io.terminal;
            const s = color_math.scheme(rgb);
            const fg: terminal.color.RGB = .{ .r = s.foreground.r, .g = s.foreground.g, .b = s.foreground.b };
            t.colors.background.set(.{ .r = rgb.r, .g = rgb.g, .b = rgb.b });
            t.colors.foreground.set(fg);
            for (s.palette, 0..) |c, i| {
                t.colors.palette.set(@intCast(i), .{ .r = c.r, .g = c.g, .b = c.b });
            }
            // 256-color content (prompt greys, cube colors) still carries
            // the OLD background's lightness: regenerate 16-255 from the
            // adjusted base 16 and the new bg/fg, keeping the base 16.
            const generated = terminal.color.generate256Color(
                t.colors.palette.current,
                .initEmpty(),
                .{ .r = rgb.r, .g = rgb.g, .b = rgb.b },
                fg,
                true,
            );
            @memcpy(t.colors.palette.current[16..], generated[16..]);
            t.flags.dirty.palette = true;
        }
        // Truecolor content is beyond every palette: have the renderer
        // enforce a contrast floor per cell (it only ever clamps upward).
        _ = cs.renderer_thread.mailbox.push(.{
            .min_contrast = @floatCast(color_math.runtime_min_contrast),
        }, .{ .forever = {} });
        cs.renderer_thread.wakeup.notify() catch {};
    }

    /// Put a banner card above the GL area. The pane's content box is
    /// horizontal in the template (the GL area is its only laid-out child),
    /// so it turns vertical here: the card takes its natural height and the
    /// terminal is laid out - and resized - below it, never under it.
    fn createBanner(self: *Self) ?*PaneBanner {
        const priv = self.private();
        const banner = PaneBanner.create(std.heap.c_allocator) catch return null;
        const gl = priv.gl_area.as(gtk.Widget);
        const parent = gl.getParent() orelse {
            banner.destroy();
            return null;
        };
        const box = gobject.ext.cast(gtk.Box, parent) orelse {
            banner.destroy();
            return null;
        };
        const box_w: *wk.GtkWidget = @ptrCast(box);
        wk.gtk_orientable_set_orientation(box_w, 1); // GTK_ORIENTATION_VERTICAL
        wk.gtk_box_prepend(box_w, banner.box);
        // A rearrange header stays on top: the banner is pushed below it
        // (pane-rearrange.md, T3564).
        if (priv.rearrange_header) |h| wk.gtk_box_reorder_child_after(box_w, h.box, null);
        // The terminal keeps at least one pixel under the card (T3560). A
        // pane's terminal starts on its GL area's first resize; a banner put
        // back by a restore before the pane is laid out, in a pane too short
        // for it, would otherwise leave the GL area at zero height - never
        // resized, so the pane never starts its shell. As on the Mac, a tall
        // banner may squeeze the terminal; it may not stop it.
        gl.setSizeRequest(-1, 1);
        banner.owner = self;
        banner.on_link = &bannerLink;
        banner.on_link_menu = &bannerLinkMenu;
        banner.pane_id = self.paneId();
        priv.banner = banner;
        return banner;
    }

    // ---- Rearrange mode (T3564) --------------------------------------------

    /// Show or hide this pane's rearrange-mode header. The first show makes
    /// it: at the top of the pane's content box, which turns vertical as it
    /// does for a banner, so the header pushes the banner and the content
    /// down instead of covering them.
    pub fn setRearrangeHeader(self: *Self, shown: bool) void {
        const priv = self.private();
        const header = priv.rearrange_header orelse blk: {
            if (!shown) return;
            break :blk self.createRearrangeHeader() orelse return;
        };
        if (header.isShown() == shown) return;
        header.setShown(shown);
        self.syncHeaderTitle();
        // The mode owns the top edge while it is on (T3709).
        if (priv.grab_handle) |g| g.refresh();
    }

    /// The hover grab handle (T3709; the `pane-drag` seam).
    pub fn grabHandle(self: *Self) ?*PaneGrabHandle.Handle {
        return self.private().grab_handle;
    }

    /// What the grab handle needs to know about this pane right now (Mac
    /// `SurfaceGrabHandle.handleVisible`, win32 `pane_grab_handle.suppressed`):
    /// no handle in rearrange mode, where the header already drags, nor in a
    /// fullscreen window holding this pane alone, nor while the pointer is
    /// hidden for typing.
    fn grabEnv(owner: *anyopaque) PaneGrabHandle.Env {
        const self: *Self = @ptrCast(@alignCast(owner));
        const priv = self.private();
        const window = ext.getAncestor(Window, self.as(gtk.Widget));
        const rearrange = if (window) |w| w.rearrangeMode() else false;
        const fullscreen = if (window) |w| w.as(gtk.Window).isFullscreen() != 0 else false;
        const bg: color_math.Rgb = priv.background_tint orelse bg: {
            const config_obj = Application.default().getConfig();
            defer config_obj.unref();
            const c = config_obj.get().background;
            break :bg .{ .r = c.r, .g = c.g, .b = c.b };
        };
        return .{
            .suppressed = rearrange or (fullscreen and !priv.is_split),
            .cursor_visible = !priv.mouse_hidden,
            .pane_bg = bg,
        };
    }

    /// Enable or disable the header's pop-out button (T3618). A pane that
    /// never showed a header has none to set; its first show is followed
    /// by the window's `syncPopOut`.
    pub fn setPopOutAllowed(self: *Self, allowed: bool) void {
        const header = self.private().rearrange_header orelse return;
        header.setPopOutEnabled(allowed);
    }

    /// The laid-out height of the pane's content - the terminal, or a
    /// viewer's page - under any header and banner (`pane-drag` seam).
    pub fn contentHeight(self: *Self) c_int {
        const priv = self.private();
        if (priv.viewer) |v| return wk.gtk_widget_get_height(@ptrCast(@alignCast(v.widget())));
        return priv.gl_area.as(gtk.Widget).getHeight();
    }

    /// The header, or null when this pane never showed one (`pane-drag`
    /// seam).
    pub fn rearrangeHeader(self: *Self) ?*PaneDrag.Header {
        return self.private().rearrange_header;
    }

    fn createRearrangeHeader(self: *Self) ?*PaneDrag.Header {
        const priv = self.private();
        const gl = priv.gl_area.as(gtk.Widget);
        const parent = gl.getParent() orelse return null;
        const box = gobject.ext.cast(gtk.Box, parent) orelse return null;
        const header = PaneDrag.Header.create(std.heap.c_allocator, self.paneId()) catch return null;
        header.drag.ghost = .{ .owner = self, .build = &dragGhostThunk };
        header.drag.pop_out = .{ .owner = self, .pop = &popOutThunk };
        const box_w: *wk.GtkWidget = @ptrCast(box);
        wk.gtk_orientable_set_orientation(box_w, 1); // GTK_ORIENTATION_VERTICAL
        wk.gtk_box_prepend(box_w, header.box);
        header.setShown(false);
        // As for a banner: the terminal keeps a pixel under the header, so
        // a pane too short for it still starts its shell (T3560).
        gl.setSizeRequest(-1, 1);
        priv.rearrange_header = header;
        return header;
    }

    /// The header names the pane the way its tab does: the user's title,
    /// else the program's, else the pane's id.
    fn syncHeaderTitle(self: *Self) void {
        const header = self.private().rearrange_header orelse return;
        const t: []const u8 = if (self.getEffectiveTitle()) |v| v else self.paneId();
        header.setTitle(t);
    }

    /// The card a drag of this pane carries (T3617, Mac `PaneDragGhost`):
    /// the pane's content - the terminal, or a viewer's page - in a card of
    /// its background with the header's label in the title strip. Also the
    /// `pane-drag --ghost` seam's, so the seam reads the card a real drag
    /// shows. The caller deinits it.
    pub fn dragGhost(self: *Self) ?PaneDragGhost.Built {
        const priv = self.private();
        const content: *wk.GtkWidget = if (priv.viewer) |v|
            @ptrCast(@alignCast(v.widget()))
        else
            @ptrCast(priv.gl_area.as(gtk.Widget));
        const title: []const u8 = if (priv.rearrange_header) |h| h.title() else if (self.getEffectiveTitle()) |v| v else self.paneId();
        const bg: color_math.Rgb = priv.background_tint orelse bg: {
            const config_obj = Application.default().getConfig();
            defer config_obj.unref();
            const c = config_obj.get().background;
            break :bg .{ .r = c.r, .g = c.g, .b = c.b };
        };
        return PaneDragGhost.build(content, title, bg);
    }

    fn dragGhostThunk(owner: *anyopaque) ?PaneDragGhost.Built {
        const self: *Self = @ptrCast(@alignCast(owner));
        return self.dragGhost();
    }

    /// The header's pop-out button, and a drag of this pane released over
    /// nothing (T3618): move the pane into a new window of its own.
    fn popOutThunk(owner: *anyopaque) PaneDrag.DropResult {
        const self: *Self = @ptrCast(@alignCast(owner));
        const window = ext.getAncestor(Window, self.as(gtk.Widget)) orelse return .{ .target = "new_window", .outcome = "not_here" };
        return Window.popOutPane(self.paneId(), window);
    }

    /// What a banner's relative links resolve against: this pane's working
    /// directory and the user's home, POSIX-joined.
    fn syncBannerPaths(self: *Self, banner: *PaneBanner) void {
        const pwd = self.private().pwd;
        banner.paths = .{
            .cwd = if (pwd) |p| p else null,
            .home = std.posix.getenv("HOME"),
            .posix = true,
        };
    }

    /// A banner link was clicked: the click table every platform shares
    /// (`banner_link.clickAction`, banners.md "Link clicks"). A plain click
    /// leaves Ghoztty (the browser; a file is revealed in the file manager),
    /// Ctrl opens a viewer split beside this pane, Ctrl+Shift gives the link
    /// a surface of its own (a viewer window; a file's default app).
    fn bannerLink(owner: *anyopaque, target: []const u8, ctrl: bool, shift: bool) void {
        const self: *Self = @ptrCast(@alignCast(owner));
        const kind = banner_link.kindOf(target);
        self.bannerLinkAction(banner_link.clickAction(kind, ctrl, shift), target);
    }

    /// A right-click on a banner link (T3561): the link menu every platform
    /// shares (`banner_link.build` - a web link's browser / side pane / new
    /// window / copy, a file's reveal / side pane / new window / default app
    /// / copy path, a `ghoztty://` link's focus / copy), popped at the press.
    /// The rows are the viewer's link menu's, so the two cannot drift. A
    /// file link is named by its path, which is what Copy Path copies.
    fn bannerLinkMenu(owner: *anyopaque, target: []const u8, x: f64, y: f64) void {
        const self: *Self = @ptrCast(@alignCast(owner));
        const priv = self.private();
        const kind = banner_link.kindOf(target);
        const owned = std.heap.c_allocator.dupeZ(u8, target) catch return;
        if (priv.banner_menu_target) |old| std.heap.c_allocator.free(old);
        priv.banner_menu_target = owned;
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const shown = if (kind == .file) banner_markup.localPath(&buf, target) orelse target else target;
        if (Viewer.linkMenuSink(std.heap.c_allocator, kind, shown)) return;
        const banner = priv.banner orelse return;
        Viewer.popLinkMenu(banner.box, kind, x, y, &onBannerMenuAction, self);
    }

    fn onBannerMenuAction(action: *wk.GSimpleAction, _: ?*anyopaque, ud: ?*anyopaque) callconv(.c) void {
        const self: *Self = @ptrCast(@alignCast(ud orelse return));
        const id = viewer_links.idFromActionName(std.mem.span(wk.g_action_get_name(action))) orelse return;
        _ = self.pickBannerMenuRow(id);
    }

    /// Run a row of the banner's last link menu on its link. False when no
    /// menu was opened. What a row's activation runs, and what the test
    /// seam calls (`pane-banner --menu-pick=<row>`).
    pub fn pickBannerMenuRow(self: *Self, id: banner_link.Id) bool {
        const target = self.private().banner_menu_target orelse return false;
        log.info("banner link menu: {s} on {s}", .{ viewer_links.actionName(id), target });
        self.bannerLinkAction(banner_link.action(id), target);
        return true;
    }

    /// What a banner link's click or menu row does with it.
    fn bannerLinkAction(self: *Self, act: banner_link.Action, target: []const u8) void {
        const kind = banner_link.kindOf(target);
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const path = if (kind == .file) banner_markup.localPath(&buf, target) else null;
        const widget: *wk.GtkWidget = @ptrCast(self);
        log.info("banner link: action={s} target={s}", .{ @tagName(act), target });
        switch (act) {
            .focus_target => IpcHandlers.focusLink(Application.default(), target, self.paneId()),
            .open_in_side_pane => {
                _ = Viewer.linkSink("split", path orelse target);
                self.openViewerSplit(path orelse target);
            },
            .open_in_new_window => {
                _ = Viewer.linkSink("window", target);
                openViewerWindow(target);
            },
            .open_with_system => if (kind == .file)
                Viewer.openWithAppFrom(std.heap.c_allocator, widget, path orelse return)
            else
                Viewer.openExternalFrom(std.heap.c_allocator, widget, target),
            .reveal_in_explorer => {
                const p = path orelse return;
                if (Viewer.linkSink("reveal", p)) return;
                Viewer.revealPathFrom(widget, p);
            },
            // A file's path, else the link as written (Copy Path / Copy Link).
            .copy => {
                const text = path orelse target;
                if (Viewer.linkSink("copy", text)) return;
                const z = std.heap.c_allocator.dupeZ(u8, text) catch return;
                defer std.heap.c_allocator.free(z);
                wk.gdk_clipboard_set_text(wk.gtk_widget_get_clipboard(widget), z.ptr);
            },
        }
    }

    fn dupeEnv(alloc: Allocator, env: []const []const u8) Allocator.Error![]const []const u8 {
        if (env.len == 0) return &.{};
        const out = try alloc.alloc([]const u8, env.len);
        var n: usize = 0;
        errdefer {
            for (out[0..n]) |e| alloc.free(e);
            alloc.free(out);
        }
        for (env) |e| {
            out[n] = try alloc.dupe(u8, e);
            n += 1;
        }
        return out;
    }

    fn freeEnv(alloc: Allocator, env: []const []const u8) void {
        if (env.len == 0) return;
        for (env) |e| alloc.free(e);
        alloc.free(env);
    }

    /// The pane's IPC name (T3370), or null when it has none.
    pub fn ipcName(self: *Self) ?[]const u8 {
        return self.private().ipc_name;
    }

    /// Give the pane an IPC name, or clear it with null.
    pub fn setIpcName(self: *Self, name: ?[]const u8) void {
        const alloc = Application.default().allocator();
        const priv = self.private();
        if (priv.ipc_name) |v| alloc.free(v);
        priv.ipc_name = null;
        if (name) |n| priv.ipc_name = alloc.dupe(u8, n) catch null;
    }

    pub fn core(self: *Self) ?*CoreSurface {
        const priv = self.private();
        return priv.core_surface;
    }

    /// Whether this pane can be seen now (T3571): its widget is mapped and
    /// its window is seen (`window_seen.paneSeen`).
    pub fn computeSeen(self: *Self) bool {
        const mapped = self.as(gtk.Widget).getMapped() != 0;
        const window_seen_now = if (ext.getAncestor(Window, self.as(gtk.Widget))) |w| w.isSeen() else false;
        return window_seen.paneSeen(mapped, window_seen_now);
    }

    /// Whether the core was last told this pane can be seen.
    pub fn isSeen(self: *Self) bool {
        return self.private().seen;
    }

    /// Recompute whether this pane can be seen and tell the core when that
    /// changed (T3571; docs/reference/background-windows.md "Terminal
    /// frames"). Only drawing stops: the terminal, its activity state and
    /// its notifications go on exactly as before.
    pub fn syncSeen(self: *Self) void {
        const priv = self.private();
        // A viewer pane has no terminal to pause. Its own polls and watches
        // gate on its box being mapped, which a minimized or suspended
        // window does not change, so it is told about the window (T3643).
        if (priv.viewer) |v| {
            const window_seen_now = if (ext.getAncestor(Window, self.as(gtk.Widget))) |w| w.isSeen() else false;
            v.setWindowSeen(window_seen_now);
            priv.seen = self.computeSeen();
            return;
        }
        const surface = priv.core_surface orelse return;
        const now = self.computeSeen();
        const told = window_seen.change(priv.seen, now) orelse return;
        priv.seen = told;
        log.info("seen: pane={s} seen={}", .{ self.paneId(), told });
        surface.occlusionCallback(told) catch |err| {
            log.warn("occlusion callback failed err={}", .{err});
        };
    }

    fn surfaceMapChanged(_: *gtk.Widget, self: *Self) callconv(.c) void {
        self.syncSeen();
    }

    /// The renderer's frames have drawn nothing for a while, or the pane
    /// went unseen, and they can give back their render targets and font
    /// atlas copies (T3645; docs/reference/memory.md "Panes that are not
    /// drawing give back their frames"). Called on the RENDER thread, which
    /// has no GL context on GTK, so the release runs on the main loop with
    /// this pane's GtkGLArea current. One queued at a time; the surface is
    /// kept alive until it has run.
    pub fn queueFrameRelease(self: *Self) void {
        const priv = self.private();
        if (priv.frame_release_queued.swap(true, .acq_rel)) return;
        _ = self.ref();
        _ = glib.idleAdd(frameReleaseIdle, self);
    }

    fn frameReleaseIdle(ud: ?*anyopaque) callconv(.c) c_int {
        const self: *Self = @ptrCast(@alignCast(ud orelse return 0));
        defer self.unref();
        const priv = self.private();
        priv.frame_release_queued.store(false, .release);
        const surface = priv.core_surface orelse return 0;
        // Unrealized, the GL resources are already gone with the context.
        if (priv.gl_area.as(gtk.Widget).getRealized() == 0) return 0;
        priv.gl_area.makeCurrent();
        if (priv.gl_area.getError()) |err| {
            log.warn("frame release: could not make the GL context current: {s}", .{err.f_message orelse "(no message)"});
            return 0;
        }
        surface.renderer.releaseQueuedFrames();
        return 0;
    }

    /// What this pane's draws and resizes have cost (T3792), for the debug
    /// `pane-seen` seam; `reset` starts a fresh measurement.
    pub fn drawStats(self: *Self, reset: bool) draw_stats.DrawStats {
        const priv = self.private();
        const out = priv.draw_stats;
        if (reset) priv.draw_stats.reset();
        return out;
    }

    /// What this pane's frames hold right now (T3645), for the debug
    /// `pane-seen` seam.
    pub fn frameMemory(self: *Self) ?renderer.Renderer.FrameMemory {
        const surface = self.private().core_surface orelse return null;
        return surface.renderer.frameMemory();
    }

    pub fn rt(self: *Self) *ApprtSurface {
        const priv = self.private();
        return &priv.rt_surface;
    }

    /// Set the parent of this surface. This will extract the information
    /// required to initialize this surface with the proper values but doesn't
    /// retain any memory.
    ///
    /// If the surface is already realized this does nothing.
    pub fn setParent(
        self: *Self,
        parent: *CoreSurface,
        context: apprt.surface.NewSurfaceContext,
    ) void {
        const priv = self.private();

        // This is a mistake! We can only set a parent before surface
        // realization. We log this because this is probably a logic error.
        if (priv.core_surface != null) {
            log.warn("setParent called after surface is already realized", .{});
            return;
        }

        // Store the context so initSurface can use it
        priv.context = context;

        // Setup our font size
        const font_size_ptr = glib.ext.create(font.face.DesiredSize);
        errdefer glib.ext.destroy(font_size_ptr);
        font_size_ptr.* = parent.font_size;
        priv.font_size_request = font_size_ptr;
        self.as(gobject.Object).notifyByPspec(properties.@"font-size-request".impl.param_spec);

        // Remainder needs a config. If there is no config we just assume
        // we aren't inheriting any of these values.
        if (priv.config) |config_obj| {
            // Setup our cwd if configured to inherit
            if (apprt.surface.shouldInheritWorkingDirectory(context, config_obj.get())) {
                if (parent.rt_surface.surface.getPwd()) |pwd| {
                    priv.pwd = glib.ext.dupeZ(u8, pwd);
                    self.as(gobject.Object).notifyByPspec(properties.pwd.impl.param_spec);
                }
            }
        }
    }

    /// Force the surface to redraw itself. Ghostty often will only redraw
    /// the terminal in reaction to internal changes. If there are external
    /// events that invalidate the surface, such as the widget moving parents,
    /// then we should force a redraw.
    pub fn redraw(self: *Self) void {
        const priv = self.private();
        priv.gl_area.queueRender();
    }

    /// Callback used to determine whether border should be shown around the
    /// surface.
    fn closureShouldBorderBeShown(
        _: *Self,
        config_: ?*Config,
        bell_ringing_: c_int,
    ) callconv(.c) c_int {
        const bell_ringing = bell_ringing_ != 0;

        // If the bell isn't ringing exit early because when the surface is
        // first created there's a race between this code being run and the
        // config being set on the surface. That way we don't overwhelm people
        // with the warning that we issue if the config isn't set and overwhelm
        // ourselves with large numbers of bug reports.
        if (!bell_ringing) return @intFromBool(false);

        const config = if (config_) |v| v.get() else {
            log.warn("config unavailable for computing whether border should be shown, likely bug", .{});
            return @intFromBool(false);
        };

        return @intFromBool(config.@"bell-features".border);
    }

    /// Callback used to determine whether unfocused-split-fill / unfocused-split-opacity
    /// should be applied to the surface
    fn closureShouldUnfocusedSplitBeShown(
        _: *Self,
        search_active: c_int,
        focused: c_int,
        is_split: c_int,
        config_: ?*Config,
    ) callconv(.c) c_int {
        // Not on glass (T3622): there focus changes only the rim and glow.
        // The config is bound so a reload that turns glass on or off
        // re-evaluates this.
        const on_glass = if (config_) |c| glass: {
            const cfg = c.get();
            break :glass pane_style.hasGlass(Window.paneStyleOf(cfg), cfg.@"macos-pane-glass");
        } else false;
        return @intFromBool(pane_style.showsUnfocusedWash(
            on_glass,
            search_active != 0,
            focused != 0,
            is_split != 0,
        ));
    }

    pub fn toggleFullscreen(self: *Self) void {
        signals.@"toggle-fullscreen".impl.emit(
            self,
            null,
            .{},
            null,
        );
    }

    pub fn toggleMaximize(self: *Self) void {
        signals.@"toggle-maximize".impl.emit(
            self,
            null,
            .{},
            null,
        );
    }

    pub fn toggleCommandPalette(self: *Self) bool {
        // TODO: pass the surface with the action
        return self.as(gtk.Widget).activateAction("win.toggle-command-palette", null) != 0;
    }

    pub fn controlInspector(
        self: *Self,
        value: apprt.Action.Value(.inspector),
    ) bool {
        // Let's see if we have an inspector already.
        const priv = self.private();
        if (priv.inspector) |inspector| switch (value) {
            .show => {},
            // Our weak ref will set our private value to null
            .toggle, .hide => inspector.as(gtk.Window).destroy(),
        } else switch (value) {
            .toggle, .show => {
                const inspector = InspectorWindow.new(self);
                inspector.present();
                inspector.as(gobject.Object).weakRef(inspectorWeakNotify, self);
                priv.inspector = inspector;
            },

            .hide => {},
        }

        return true;
    }

    /// Redraw our inspector, if there is one associated with this surface.
    pub fn redrawInspector(self: *Self) void {
        const priv = self.private();
        if (priv.inspector) |v| v.queueRender();
    }

    /// Handle a key sequence action from the apprt.
    pub fn keySequenceAction(
        self: *Self,
        value: apprt.action.KeySequence,
    ) Allocator.Error!void {
        const priv = self.private();
        const alloc = Application.default().allocator();

        self.as(gobject.Object).freezeNotify();
        defer self.as(gobject.Object).thawNotify();
        self.as(gobject.Object).notifyByPspec(properties.@"key-sequence".impl.param_spec);

        switch (value) {
            .trigger => |trigger| {
                // Convert the trigger to a human-readable label
                var buf: std.Io.Writer.Allocating = .init(alloc);
                defer buf.deinit();
                if (gtk_key.labelFromTrigger(&buf.writer, trigger)) |success| {
                    if (!success) return;
                } else |_| return error.OutOfMemory;

                // Make space
                try priv.key_sequence.ensureUnusedCapacity(alloc, 1);

                // Copy and append
                const duped = try buf.toOwnedSliceSentinel(0);
                errdefer alloc.free(duped);
                priv.key_sequence.appendAssumeCapacity(duped);
            },
            .end => {
                // Free all the stored strings and clear
                for (priv.key_sequence.items) |s| alloc.free(s);
                priv.key_sequence.clearAndFree(alloc);
            },
        }
    }

    /// Handle a key table action from the apprt.
    pub fn keyTableAction(
        self: *Self,
        value: apprt.action.KeyTable,
    ) Allocator.Error!void {
        const priv = self.private();
        const alloc = Application.default().allocator();

        self.as(gobject.Object).freezeNotify();
        defer self.as(gobject.Object).thawNotify();
        self.as(gobject.Object).notifyByPspec(properties.@"key-table".impl.param_spec);

        switch (value) {
            .activate => |name| {
                // Duplicate the name string and push onto stack
                const duped = try alloc.dupeZ(u8, name);
                errdefer alloc.free(duped);
                try priv.key_tables.append(alloc, duped);
            },
            .deactivate => {
                // Pop and free the top table
                if (priv.key_tables.pop()) |s| alloc.free(s);
            },
            .deactivate_all => {
                // Free all tables and clear
                for (priv.key_tables.items) |s| alloc.free(s);
                priv.key_tables.clearAndFree(alloc);
            },
        }
    }

    pub fn showOnScreenKeyboard(self: *Self, event: ?*gdk.Event) bool {
        const priv = self.private();
        return priv.im_context.as(gtk.IMContext).activateOsk(event) != 0;
    }

    /// Set the scrollbar state for this surface. This will setup the
    /// properties for our Gtk.Scrollable interface properly.
    pub fn setScrollbar(self: *Self, scrollbar: terminal.Scrollbar) void {
        // Update existing adjustment in-place. If we don't have an
        // adjustment then we do nothing because we're not part of a
        // scrolled window.
        const vadj = self.getVAdjustment() orelse return;

        // Check if values match existing adjustment and skip update if so
        const value: f64 = @floatFromInt(scrollbar.offset);
        const upper: f64 = @floatFromInt(scrollbar.total);
        const page_size: f64 = @floatFromInt(scrollbar.len);

        if (std.math.approxEqAbs(f64, vadj.getValue(), value, 0.001) and
            std.math.approxEqAbs(f64, vadj.getUpper(), upper, 0.001) and
            std.math.approxEqAbs(f64, vadj.getPageSize(), page_size, 0.001))
        {
            return;
        }

        // If we have a vadjustment we MUST have the signal group since
        // it is setup in the prop handler.
        const priv = self.private();
        const group = priv.vadj_signal_group.?;

        // During manual scrollbar changes from Ghostty core we don't
        // want to emit value-changed signals so we block them. This would
        // cause a waste of resources at best and infinite loops at worst.
        group.block();
        defer group.unblock();

        vadj.configure(
            value, // value: current scroll position
            0, // lower: minimum value
            upper, // upper: maximum value (total scrollable area)
            1, // step_increment: amount to scroll on arrow click
            page_size, // page_increment: amount to scroll on page up/down
            page_size, // page_size: size of visible area
        );
    }

    /// Set the current progress report state.
    pub fn setProgressReport(
        self: *Self,
        value: terminal.osc.Command.ProgressReport,
    ) void {
        const priv = self.private();

        // The sidebar's busy reads every report, whether or not the bar is
        // drawn (T3824).
        self.noteBusyReport(value);

        // No matter what, we stop the timer because if we're removing
        // then we're done and otherwise we restart it.
        if (priv.progress_bar_timer) |timer| {
            if (glib.Source.remove(timer) == 0) {
                log.warn("unable to remove progress bar timer", .{});
            }
            priv.progress_bar_timer = null;
        }

        if (priv.config) |config| {
            if (!config.get().@"progress-style") {
                log.debug("progress_report action blocked by config", .{});
                priv.progress_bar_overlay.as(gtk.Widget).setVisible(@intFromBool(false));
                return;
            }
        }

        const progress_bar = priv.progress_bar_overlay;
        switch (value.state) {
            // Remove the progress bar
            .remove => {
                progress_bar.as(gtk.Widget).setVisible(@intFromBool(false));
                return;
            },

            // Set the progress bar to a fixed value if one was provided, otherwise pulse.
            // Remove the `error` CSS class so that the progress bar shows as normal.
            .set => {
                progress_bar.as(gtk.Widget).removeCssClass("error");
                if (value.progress) |progress| {
                    progress_bar.setFraction(computeFraction(progress));
                } else {
                    progress_bar.pulse();
                }
            },

            // Set the progress bar to a fixed value if one was provided, otherwise pulse.
            // Set the `error` CSS class so that the progress bar shows as an error color.
            .@"error" => {
                progress_bar.as(gtk.Widget).addCssClass("error");
                if (value.progress) |progress| {
                    progress_bar.setFraction(computeFraction(progress));
                } else {
                    progress_bar.pulse();
                }
            },

            // The state of progress is unknown, so pulse the progress bar to
            // indicate that things are still happening.
            .indeterminate => {
                progress_bar.pulse();
            },

            // If a progress value was provided, set the progress bar to that value.
            // Don't pulse the progress bar as that would indicate that things were
            // happening. Otherwise this is mainly used to keep the progress bar on
            // screen instead of timing out.
            .pause => {
                if (value.progress) |progress| {
                    progress_bar.setFraction(computeFraction(progress));
                }
            },
        }

        // Assume all states lead to visibility
        assert(value.state != .remove);
        progress_bar.as(gtk.Widget).setVisible(@intFromBool(true));

        // Start our timer to remove bad actor programs that stall
        // the progress bar.
        const progress_bar_timeout_seconds = 15;
        assert(priv.progress_bar_timer == null);
        priv.progress_bar_timer = glib.timeoutAdd(
            progress_bar_timeout_seconds * std.time.ms_per_s,
            progressBarTimer,
            self,
        );
    }

    /// The progress bar hasn't been updated by the TUI recently, remove it.
    fn progressBarTimer(ud: ?*anyopaque) callconv(.c) c_int {
        const self: *Self = @ptrCast(@alignCast(ud.?));
        const priv = self.private();
        priv.progress_bar_timer = null;
        self.setProgressReport(.{ .state = .remove });
        return @intFromBool(glib.SOURCE_REMOVE);
    }

    /// Request that this terminal come to the front and become focused.
    /// It is up to the embedding widget to react to this.
    pub fn present(self: *Self) void {
        signals.@"present-request".impl.emit(
            self,
            null,
            .{},
            null,
        );
    }

    pub fn commandFinished(self: *Self, value: apprt.Action.Value(.command_finished)) bool {
        const app = Application.default();
        const alloc = app.allocator();
        const priv: *Private = self.private();

        const notify_next_command_finish = notify: {
            const simple_action_group = priv.action_group orelse break :notify false;
            const action_group = simple_action_group.as(gio.ActionGroup);
            const state = action_group.getActionState("notify-on-next-command-finish") orelse break :notify false;
            const bool_variant_type = glib.ext.VariantType.newFor(bool);
            defer bool_variant_type.free();
            if (state.isOfType(bool_variant_type) == 0) break :notify false;
            const notify = state.getBoolean() != 0;
            action_group.changeActionState("notify-on-next-command-finish", glib.Variant.newBoolean(@intFromBool(false)));
            break :notify notify;
        };

        const config = priv.config orelse return false;

        const cfg = config.get();

        if (!notify_next_command_finish) {
            if (cfg.@"notify-on-command-finish" == .never) return true;
            if (cfg.@"notify-on-command-finish" == .unfocused and self.getFocused()) return true;
        }

        if (value.duration.lte(cfg.@"notify-on-command-finish-after")) return true;

        const action = cfg.@"notify-on-command-finish-action";

        if (action.bell) self.setBellRinging(true);

        if (action.notify) notify: {
            const title_ = title: {
                const exit_code = value.exit_code orelse break :title i18n._("Command Finished");
                if (exit_code == 0) break :title i18n._("Command Succeeded");
                break :title i18n._("Command Failed");
            };
            const title = std.mem.span(title_);
            const body = body: {
                const exit_code = value.exit_code orelse break :body std.fmt.allocPrintSentinel(
                    alloc,
                    "Command took {f}.",
                    .{value.duration.round(std.time.ns_per_ms)},
                    0,
                ) catch break :notify;
                break :body std.fmt.allocPrintSentinel(
                    alloc,
                    "Command took {f} and exited with code {d}.",
                    .{ value.duration.round(std.time.ns_per_ms), exit_code },
                    0,
                ) catch break :notify;
            };
            defer alloc.free(body);

            self.sendDesktopNotification(title, body);
        }

        return true;
    }

    /// Get the readonly state from the core surface.
    pub fn getReadonly(self: *Self) bool {
        const priv: *Private = self.private();
        const surface = priv.core_surface orelse return false;
        return surface.readonly;
    }

    /// Notify anyone interested that the readonly status has changed.
    pub fn setReadonly(self: *Self, _: apprt.Action.Value(.readonly)) bool {
        self.as(gobject.Object).notifyByPspec(properties.readonly.impl.param_spec);

        return true;
    }

    /// Key press event (press or release).
    ///
    /// At a high level, we want to construct an `input.KeyEvent` and
    /// pass that to `keyCallback`. At a low level, this is more complicated
    /// than it appears because we need to construct all of this information
    /// and its not given to us.
    ///
    /// For all events, we run the GdkEvent through the input method context.
    /// This allows the input method to capture the event and trigger
    /// callbacks such as preedit, commit, etc.
    ///
    /// There are a couple important aspects to the prior paragraph: we must
    /// send ALL events through the input method context. This is because
    /// input methods use both key press and key release events to determine
    /// the state of the input method. For example, fcitx uses key release
    /// events on modifiers (i.e. ctrl+shift) to switch the input method.
    ///
    /// We set some state to note we're in a key event (self.in_keyevent)
    /// because some of the input method callbacks change behavior based on
    /// this state. For example, we don't want to send character events
    /// like "a" via the input "commit" event if we're actively processing
    /// a keypress because we'd lose access to the keycode information.
    /// However, a "commit" event may still happen outside of a keypress
    /// event from e.g. a tablet or on-screen keyboard.
    ///
    /// Finally, we take all of the information in order to determine if we have
    /// a unicode character or if we have to map the keyval to a code to
    /// get the underlying logical key, etc.
    ///
    /// Then we can emit the keyCallback.
    pub fn keyEvent(
        self: *Surface,
        action: input.Action,
        ec_key: *gtk.EventControllerKey,
        keyval: c_uint,
        keycode: c_uint,
        gtk_mods: gdk.ModifierType,
    ) bool {
        //log.warn("keyEvent action={}", .{action});
        // A viewer pane's keys are the web view's, and its pane chords are
        // the viewer's own capture-phase controller's (T3412); there is no
        // terminal to encode them for.
        if (self.private().viewer != null) return false;
        const event = ec_key.as(gtk.EventController).getCurrentEvent() orelse return false;
        const key_event = gobject.ext.cast(gdk.KeyEvent, event) orelse return false;
        const priv = self.private();

        // The block below is all related to input method handling. See the function
        // comment for some high level details and then the comments within
        // the block for more specifics.
        {
            // This can trigger an input method so we need to notify the im context
            // where the cursor is so it can render the dropdowns in the correct
            // place.
            if (priv.core_surface) |surface| {
                const ime_point = surface.imePoint();
                priv.im_context.as(gtk.IMContext).setCursorLocation(&.{
                    .f_x = @intFromFloat(ime_point.x),
                    .f_y = @intFromFloat(ime_point.y),
                    .f_width = 1,
                    .f_height = 1,
                });
            }

            // We note that we're in a keypress because we want some logic to
            // depend on this. For example, we don't want to send character events
            // like "a" via the input "commit" event if we're actively processing
            // a keypress because we'd lose access to the keycode information.
            //
            // We have to maintain some additional state here of whether we
            // were composing because different input methods call the callbacks
            // in different orders. For example, ibus calls commit THEN preedit
            // end but simple calls preedit end THEN commit.
            priv.in_keyevent = if (priv.im_composing) .composing else .not_composing;
            defer priv.in_keyevent = .false;

            // Pass the event through the input method which returns true if handled.
            // Confusingly, not all events handled by the input method result
            // in this returning true so we have to maintain some additional
            // state about whether we were composing or not to determine if
            // we should proceed with key encoding.
            //
            // Cases where the input method does not mark the event as handled:
            //
            // - If we change the input method via keypress while we have preedit
            //   text, the input method will commit the pending text but will not
            //   mark it as handled. We use the `.composing` state to detect
            //   this case.
            //
            // - If we switch input methods (i.e. via ctrl+shift with fcitx),
            //   the input method will handle the key release event but will not
            //   mark it as handled. I don't know any way to detect this case so
            //   it will result in a key event being sent to the key callback.
            //   For Kitty text encoding, this will result in modifiers being
            //   triggered despite being technically consumed. At the time of
            //   writing, both Kitty and Alacritty have the same behavior. I
            //   know of no way to fix this.
            const im_handled = priv.im_context.as(gtk.IMContext).filterKeypress(event) != 0;
            // log.warn("GTKIM: im_handled={} im_len={} im_composing={}", .{
            //     im_handled,
            //     self.im_len,
            //     self.im_composing,
            // });

            // If the input method handled the event, you would think we would
            // never proceed with key encoding for Ghostty but that is not the
            // case. Input methods will handle basic character encoding like
            // typing "a" and we want to associate that with the key event.
            // So we have to check additional state to determine if we exit.
            if (im_handled) {
                // If we are composing then we're in a preedit state and do
                // not want to encode any keys. For example: type a deadkey
                // such as single quote on a US international keyboard layout.
                if (priv.im_composing) return true;

                // If we were composing and now we're not, it means that we committed
                // the text. We also don't want to encode a key event for this.
                // Example: enable Japanese input method, press "konn" and then
                // press enter. The final enter should not be encoded and "konn"
                // (in hiragana) should be written as "こん".
                if (priv.in_keyevent == .composing) return true;

                // Not composing and our input method buffer is empty. This could
                // mean that the input method reacted to this event by activating
                // an onscreen keyboard or something equivalent. We don't know.
                // But the input method handled it and didn't give us text so
                // we will just assume we should not encode this. This handles a
                // real scenario when ibus starts the emoji input method
                // (super+.).
                if (priv.im_len == 0) return true;
            }

            // At this point, for the sake of explanation of internal state:
            // it is possible that im_len > 0 and im_composing == false. This
            // means that we received a commit event from the input method that
            // we want associated with the key event. This is common: its how
            // basic character translation for simple inputs like "a" work.
        }

        // We always reset the length of the im buffer. There's only one scenario
        // we reach this point with im_len > 0 and that's if we received a commit
        // event from the input method. We don't want to keep that state around
        // since we've handled it here.
        defer priv.im_len = 0;

        // Get the keyvals for this event.
        const keyval_unicode = gdk.keyvalToUnicode(keyval);
        const keyval_unicode_unshifted: u21 = gtk_key.keyvalUnicodeUnshifted(
            priv.gl_area.as(gtk.Widget),
            key_event,
            keycode,
        );

        // We want to get the physical unmapped key to process physical keybinds.
        // (These are keybinds explicitly marked as requesting physical mapping).
        const physical_key = keycode: {
            const w3c_key: input.Key = w3c: for (input.keycodes.entries) |entry| {
                if (entry.native == keycode) break :w3c entry.key;
            } else .unidentified;

            // Consult the pre-remapped XKB keyval/keysym to get the (possibly)
            // remapped key. If the W3C key or the remapped key
            // is eligible for remapping, we use it.
            //
            // See the docs for `shouldBeRemappable` for why we even have to
            // do this in the first place.
            if (gtk_key.keyFromKeyval(keyval)) |remapped| {
                if (w3c_key.shouldBeRemappable() or remapped.shouldBeRemappable())
                    break :keycode remapped;
            }

            // Return the original physical key
            break :keycode w3c_key;
        };

        // Get our modifier for the event
        const mods: input.Mods = gtk_key.eventMods(
            event,
            physical_key,
            gtk_mods,
            action,
            Application.default().winproto(),
        );

        // Get our consumed modifiers
        const consumed_mods: input.Mods = consumed: {
            const T = @typeInfo(gdk.ModifierType);
            std.debug.assert(T.@"struct".layout == .@"packed");
            const I = T.@"struct".backing_integer.?;

            const masked = @as(I, @bitCast(key_event.getConsumedModifiers())) & @as(I, gdk.MODIFIER_MASK);
            break :consumed gtk_key.translateMods(@bitCast(masked));
        };

        // log.debug("key pressed key={} keyval={x} physical_key={} composing={} text_len={} mods={}", .{
        //     key,
        //     keyval,
        //     physical_key,
        //     priv.im_composing,
        //     priv.im_len,
        //     mods,
        // });

        // If we have no UTF-8 text, we try to convert our keyval to
        // a text value. We have to do this because GTK will not process
        // "Ctrl+Shift+1" (on US keyboards) as "Ctrl+!" but instead as "".
        // But the keyval is set correctly so we can at least extract that.
        if (priv.im_len == 0 and keyval_unicode > 0) im: {
            if (std.math.cast(u21, keyval_unicode)) |cp| {
                // We don't want to send control characters as IM
                // text. Control characters are handled already by
                // the encoder directly.
                if (cp < 0x20) break :im;

                if (std.unicode.utf8Encode(cp, &priv.im_buf)) |len| {
                    priv.im_len = len;
                } else |_| {}
            }
        }

        // Invoke the core Ghostty logic to handle this input.
        const surface = priv.core_surface orelse return false;
        const effect = surface.keyCallback(.{
            .action = action,
            .key = physical_key,
            .mods = mods,
            .consumed_mods = consumed_mods,
            .composing = priv.im_composing,
            .utf8 = priv.im_buf[0..priv.im_len],
            .unshifted_codepoint = keyval_unicode_unshifted,
        }) catch |err| {
            log.err("error in key callback err={}", .{err});
            return false;
        };

        switch (effect) {
            .closed => return true,
            .ignored => {},
            .consumed => if (action == .press or action == .repeat) {
                // If we were in the composing state then we reset our context.
                // We do NOT want to reset if we're not in the composing state
                // because there is other IME state that we want to preserve,
                // such as quotation mark ordering for Chinese input.
                if (priv.im_composing) {
                    priv.im_context.as(gtk.IMContext).reset();
                    surface.preeditCallback(null) catch {};
                }

                // Bell stops ringing when any key is pressed that is used by
                // the core in any way.
                self.setBellRinging(false);

                return true;
            },
        }

        return false;
    }

    /// Prompt for a manual title change for the surface.
    pub fn promptTitle(self: *Self) void {
        const priv = self.private();
        const dialog = TitleDialog.new(.surface, priv.title_override orelse priv.title);
        _ = TitleDialog.signals.set.connect(
            dialog,
            *Self,
            titleDialogSet,
            self,
            .{},
        );

        dialog.present(self.as(gtk.Widget));
    }

    /// Scale x/y by the GDK device scale.
    fn scaledCoordinates(
        self: *Self,
        x: f64,
        y: f64,
    ) struct { x: f64, y: f64 } {
        const gl_area = self.private().gl_area;
        const scale_factor: f64 = @floatFromInt(
            gl_area.as(gtk.Widget).getScaleFactor(),
        );

        return .{
            .x = x * scale_factor,
            .y = y * scale_factor,
        };
    }

    //---------------------------------------------------------------
    // Libghostty Callbacks

    pub fn close(self: *Self) void {
        signals.@"close-request".impl.emit(
            self,
            null,
            .{},
            null,
        );
    }

    /// Whether this pane's shell has exited (T3590: a tab of only those has
    /// nothing an undo could bring back).
    pub fn hasChildExited(self: *Self) bool {
        return self.private().child_exited;
    }

    pub fn childExited(
        self: *Self,
        data: apprt.surface.Message.ChildExited,
    ) bool {
        // Even if we don't support the overlay, we still keep our property
        // up to date for anyone listening.
        const priv = self.private();
        priv.child_exited = true;
        self.as(gobject.Object).notifyByPspec(
            properties.@"child-exited".impl.param_spec,
        );

        // If we have the noop child exited overlay then we don't do anything
        // for child exited. The false return will force libghostty to show
        // the normal text-based message.
        if (comptime @hasDecl(ChildExited, "noop")) {
            return false;
        }

        priv.child_exited_overlay.setData(&data);
        return true;
    }

    pub fn getContentScale(self: *Self) apprt.ContentScale {
        const priv = self.private();
        const gl_area = priv.gl_area;

        const gtk_scale: f32 = scale: {
            const widget = gl_area.as(gtk.Widget);
            // Future: detect GTK version 4.12+ and use gdk_surface_get_scale so we
            // can support fractional scaling.
            const scale = widget.getScaleFactor();
            if (scale <= 0) {
                log.warn("gtk_widget_get_scale_factor returned a non-positive number: {}", .{scale});
                break :scale 1.0;
            }
            break :scale @floatFromInt(scale);
        };

        // Also scale using font-specific DPI, which is often exposed to the user
        // via DE accessibility settings (see https://docs.gtk.org/gtk4/class.Settings.html).
        const xft_dpi_scale = xft_scale: {
            // gtk-xft-dpi is font DPI multiplied by 1024. See
            // https://docs.gtk.org/gtk4/property.Settings.gtk-xft-dpi.html
            const gtk_xft_dpi = gsettings.get(.@"gtk-xft-dpi") orelse {
                log.warn("gtk-xft-dpi was not set, using default value", .{});
                break :xft_scale 1.0;
            };

            // Use a value of 1.0 for the XFT DPI scale if the setting is <= 0
            // See:
            // https://gitlab.gnome.org/GNOME/libadwaita/-/commit/a7738a4d269bfdf4d8d5429ca73ccdd9b2450421
            // https://gitlab.gnome.org/GNOME/libadwaita/-/commit/9759d3fd81129608dd78116001928f2aed974ead
            if (gtk_xft_dpi <= 0) {
                log.warn("gtk-xft-dpi has invalid value ({}), using default", .{gtk_xft_dpi});
                break :xft_scale 1.0;
            }

            // As noted above gtk-xft-dpi is multiplied by 1024, so we divide by
            // 1024, then divide by the default value (96) to derive a scale. Note
            // gtk-xft-dpi can be fractional, so we use floating point math here.
            const xft_dpi: f32 = @as(f32, @floatFromInt(gtk_xft_dpi)) / 1024.0;
            break :xft_scale xft_dpi / 96.0;
        };

        const scale = gtk_scale * xft_dpi_scale;
        return .{ .x = scale, .y = scale };
    }

    pub fn getSize(self: *Self) apprt.SurfaceSize {
        const priv = self.private();
        // By the time this is called, we should be in a widget tree.
        // This should not be called before that. We ensure this by initializing
        // the surface in `glareaResize`. This is VERY important because it
        // avoids the pty having an incorrect initial size.
        assert(priv.size.width >= 0 and priv.size.height >= 0);
        return priv.size;
    }

    pub fn getCursorPos(self: *Self) apprt.CursorPos {
        return self.private().cursor_pos;
    }

    /// DEBUG-ONLY test seam (T3565, the `pane-mouse` IPC seam): the pointer
    /// moves to `pos` (surface pixels, the space `ecMouseMotion` reports in)
    /// with `mods` held, exactly as a motion event would deliver it - the
    /// position is stored where `getCursorPos` reads it back, so a click or
    /// Copy URL that follows sees the same pointer. The headless harness has
    /// no pointer to move. False when the pane has no terminal.
    pub fn testPointerMove(self: *Self, pos: apprt.CursorPos, mods: input.Mods) bool {
        if (comptime !build_config.is_debug) return false;
        const priv = self.private();
        const core_surface = priv.core_surface orelse return false;
        priv.cursor_pos = pos;
        core_surface.cursorPosCallback(pos, mods) catch |err| {
            log.warn("test pointer move failed err={}", .{err});
            return false;
        };
        return true;
    }

    /// DEBUG-ONLY test seam (T3565): the GDK clipboard this pane copies to
    /// for `clipboard_type` - the same object `Clipboard.set` fills, so a
    /// test reads back exactly what a copy offered.
    pub fn testClipboard(self: *Self, clipboard_type: apprt.Clipboard) ?*gdk.Clipboard {
        if (comptime !build_config.is_debug) return null;
        return Clipboard.get(self.private().gl_area.as(gtk.Widget), clipboard_type);
    }

    /// T3337: ride the shared local-agent connection when session persistence
    /// is on, the way the Mac (`LocalAgentManager`) and win32
    /// (`Surface.remoteBackend`) back every local pane. `local_shell_integration`
    /// is the core's "this agent IS this machine" signal: it injects shell
    /// integration and the GHOSTTY_* env, forwards this machine's working
    /// directory, and pins the session so it survives the app.
    pub fn remoteBackend(self: *Self) ?CoreSurface.RemoteBackend {
        const priv = self.private();
        // T3597: a remote machine's pane OPENs on that machine's agent, with
        // only REMOTE-native values - no shell integration, no local cwd or
        // shell (core's stall-fix invariant), whatever session persistence
        // says about local panes.
        if (priv.remote_link) |link| return .{
            .connection = link.conn(),
            .local_shell_integration = false,
            .working_directory = priv.remote_working_directory,
            .shell = priv.remote_shell,
            // T3671: a restored relay window's pane re-ATTACHes.
            .session_id = priv.restore_session_id,
        };
        const config = if (priv.config) |c| c.get() else return null;
        if (!config.@"session-persistence") return null;
        const app = Application.default();
        const conn = app.rt().local_agent.sharedConnection() orelse return null;
        // T3397: a restored pane re-ATTACHes its recorded session, painting
        // the quit-time screen while the agent gap-fills from its offset.
        return .{
            .connection = conn,
            .local_shell_integration = true,
            .session_id = priv.restore_session_id,
            .restore_snapshot = priv.restore_snapshot,
            .restore_offset = priv.restore_offset,
            // T3560: the pane's own banner is already back, so the
            // session-interrupted notice stays in the scrollback.
            .pane_banner_restored = priv.banner_restored,
        };
    }

    pub fn defaultTermioEnv(self: *Self) !std.process.EnvMap {
        const app = Application.default();
        const alloc = app.allocator();
        var env = try internal_os.getEnvMap(alloc);
        errdefer env.deinit();

        if (app.savedLanguage()) |language| {
            try env.put("LANG", language);
        } else {
            env.remove("LANG");
        }

        // Don't leak these GTK environment variables to child processes.
        env.remove("GDK_DEBUG");
        env.remove("GDK_DISABLE");
        env.remove("GSK_RENDERER");

        // Remove some environment variables that are set when Ghostty is launched
        // from a `.desktop` file, by D-Bus activation, or systemd.
        env.remove("GIO_LAUNCHED_DESKTOP_FILE");
        env.remove("GIO_LAUNCHED_DESKTOP_FILE_PID");
        env.remove("DBUS_STARTER_ADDRESS");
        env.remove("DBUS_STARTER_BUS_TYPE");
        env.remove("INVOCATION_ID");
        env.remove("JOURNAL_STREAM");
        env.remove("NOTIFY_SOCKET");

        // An AppImage's AppRun points GIO, GStreamer, gdk-pixbuf and
        // XDG_DATA_DIRS into its own mount; give the shell back what it
        // changed (T3658).
        try appimage_env.restore(alloc, &env);

        // Unset environment varies set by snaps if we're running in a snap.
        // This allows Ghostty to further launch additional snaps.
        if (comptime build_config.snap) {
            if (env.get("SNAP") != null) try filterSnapPaths(
                alloc,
                &env,
            );
        }

        // This is a hack because it ties ourselves (optionally) to the
        // Window class. The right solution we should do is emit a signal
        // here where the handler can modify our EnvMap, but boxing the
        // EnvMap is a bit annoying so I'm punting it.
        if (ext.getAncestor(Window, self.as(gtk.Widget))) |window| {
            try window.winproto().addSubprocessEnv(&env);

            if (window.isQuickTerminal()) {
                try env.put("GHOSTTY_QUICK_TERMINAL", "1");
            }
        }

        return env;
    }

    /// Filter out environment variables that start with forbidden prefixes.
    fn filterSnapPaths(gpa: std.mem.Allocator, env_map: *std.process.EnvMap) !void {
        comptime assert(build_config.snap);

        const snap_vars = [_][]const u8{
            "SNAP",
            "SNAP_USER_COMMON",
            "SNAP_USER_DATA",
            "SNAP_DATA",
            "SNAP_COMMON",
        };

        // Use an arena because everything in this function is temporary.
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const alloc = arena.allocator();

        var env_to_remove: std.ArrayList([]const u8) = .empty;
        var env_to_update: std.ArrayList(struct {
            key: []const u8,
            value: []const u8,
        }) = .empty;

        var it = env_map.iterator();
        while (it.next()) |entry| {
            const key = entry.key_ptr.*;
            const value = entry.value_ptr.*;

            // Ignore fields we set ourself
            if (std.mem.eql(u8, key, "TERMINFO")) continue;
            if (std.mem.startsWith(u8, key, "GHOSTTY")) continue;

            // Any env var starting with SNAP must be removed
            if (std.mem.startsWith(u8, key, "SNAP_")) {
                try env_to_remove.append(alloc, key);
                continue;
            }

            var filtered_paths: std.ArrayList([]const u8) = .empty;
            var modified = false;
            var paths = std.mem.splitAny(u8, value, ":");
            while (paths.next()) |path| {
                var include = true;
                for (snap_vars) |k| if (env_map.get(k)) |snap_path| {
                    if (snap_path.len == 0) continue;
                    if (std.mem.startsWith(u8, path, snap_path)) {
                        include = false;
                        modified = true;
                        break;
                    }
                };
                if (include) try filtered_paths.append(alloc, path);
            }

            if (modified) {
                if (filtered_paths.items.len > 0) {
                    const new_value = try std.mem.join(alloc, ":", filtered_paths.items);
                    try env_to_update.append(alloc, .{ .key = key, .value = new_value });
                } else {
                    try env_to_remove.append(alloc, key);
                }
            }
        }

        for (env_to_update.items) |item| try env_map.put(
            item.key,
            item.value,
        );
        for (env_to_remove.items) |key| _ = env_map.remove(key);
    }

    pub fn clipboardRequest(
        self: *Self,
        clipboard_type: apprt.Clipboard,
        state: apprt.ClipboardRequest,
    ) !bool {
        return try Clipboard.request(
            self,
            clipboard_type,
            state,
        );
    }

    pub fn setClipboard(
        self: *Self,
        clipboard_type: apprt.Clipboard,
        contents: []const apprt.ClipboardContent,
        confirm: bool,
    ) void {
        Clipboard.set(
            self,
            clipboard_type,
            contents,
            confirm,
        );
    }

    /// Focus this surface. This properly focuses the input part of
    /// our surface.
    pub fn grabFocus(self: *Self) void {
        const priv = self.private();
        if (priv.viewer) |v| {
            // The page, not the nav bar above it (T3412): grabbing the
            // viewer's box would hand focus to its first button.
            v.focusContent();
            return;
        }
        _ = priv.gl_area.as(gtk.Widget).grabFocus();
    }

    pub fn sendDesktopNotification(self: *Self, title: [:0]const u8, body: [:0]const u8) void {
        const app = Application.default();
        const priv: *Private = self.private();

        const core_surface = priv.core_surface orelse {
            log.warn("can't send notification because there is no core surface", .{});
            return;
        };

        const t = switch (title.len) {
            0 => "Ghostty",
            else => title,
        };

        const notification = gio.Notification.new(t);
        defer notification.unref();
        notification.setBody(body);

        const icon = gio.ThemedIcon.new("com.dzearing.ghoztty");
        defer icon.unref();
        notification.setIcon(icon.as(gio.Icon));

        const pointer = glib.Variant.newUint64(core_surface.id);
        notification.setDefaultActionAndTargetValue(
            "app.present-surface",
            pointer,
        );

        // We set the notification ID to the body content. If the content is the
        // same, this notification may replace a previous notification
        const gio_app = app.as(gio.Application);
        gio_app.sendNotification(body, notification);
    }

    //---------------------------------------------------------------
    // Virtual Methods

    fn init(self: *Self, _: *Class) callconv(.c) void {
        gtk.Widget.initTemplate(self.as(gtk.Widget));

        // Initialize our actions
        self.initActionMap();

        const priv = self.private();

        // Initialize some private fields so they aren't undefined
        priv.rt_surface = .{ .surface = self };
        priv.precision_scroll = false;
        priv.cursor_pos = .{ .x = 0, .y = 0 };
        priv.mouse_shape = .text;
        priv.mouse_hidden = false;
        priv.focused = true;
        priv.size = .{ .width = 0, .height = 0 };
        priv.vadj_signal_group = null;
        _ = pane_id_mod.generate(&priv.pane_id);

        // T3571: a background tab, a pane behind a stacked row's strip and a
        // window put away unmap the pane; showing it maps it again.
        _ = gtk.Widget.signals.map.connect(self.as(gtk.Widget), *Self, surfaceMapChanged, self, .{});
        _ = gtk.Widget.signals.unmap.connect(self.as(gtk.Widget), *Self, surfaceMapChanged, self, .{});

        // If our configuration is null then we get the configuration
        // from the application.
        if (priv.config == null) {
            const app = Application.default();
            priv.config = app.getConfig();
        }

        // Setup our input method state
        priv.in_keyevent = .false;
        priv.im_composing = false;
        priv.im_len = 0;

        // Read GTK primary paste setting
        priv.gtk_enable_primary_paste = gsettings.get(.@"gtk-enable-primary-paste") orelse true;

        // Set up to handle items being dropped on our surface. Files can be dropped
        // from Nautilus and strings can be dropped from many programs. The order
        // of these types matter.
        var drop_target_types = [_]gobject.Type{
            gdk.FileList.getGObjectType(),
            gio.File.getGObjectType(),
            gobject.ext.types.string,
        };
        priv.drop_target.setGtypes(&drop_target_types, drop_target_types.len);

        // Setup properties we can't set from our Blueprint file.
        self.as(gtk.Widget).setCursorFromName("text");

        // The hover grab handle (T3709): with rearrange mode off, a grip at
        // the pane's top edge that drags the pane the way the header does.
        if (PaneGrabHandle.Handle.create(
            std.heap.c_allocator,
            @ptrCast(priv.terminal_page),
            self.paneId(),
            self,
            &grabEnv,
        )) |h| {
            h.drag.ghost = .{ .owner = self, .build = &dragGhostThunk };
            h.drag.pop_out = .{ .owner = self, .pop = &popOutThunk };
            priv.grab_handle = h;
        } else |err| log.warn("grab handle create failed err={}", .{err});

        // Initialize our config
        self.propConfig(undefined, null);
    }

    fn initActionMap(self: *Self) void {
        const priv: *Private = self.private();

        const actions = [_]ext.actions.Action(Self){
            .init(
                "prompt-title",
                actionPromptTitle,
                null,
            ),
            .initStateful(
                "notify-on-next-command-finish",
                actionNotifyOnNextCommandFinish,
                null,
                glib.Variant.newBoolean(@intFromBool(false)),
            ),
        };

        priv.action_group = ext.actions.addAsGroup(Self, self, "surface", &actions);
    }

    fn dispose(self: *Self) callconv(.c) void {
        const priv = self.private();

        if (priv.config) |v| {
            v.unref();
            priv.config = null;
        }

        if (priv.vadj_signal_group) |group| {
            group.setTarget(null);
            group.as(gobject.Object).unref();
            priv.vadj_signal_group = null;
        }

        if (priv.hadj) |v| {
            v.as(gobject.Object).unref();
            priv.hadj = null;
        }

        if (priv.vadj) |v| {
            v.as(gobject.Object).unref();
            priv.vadj = null;
        }

        if (priv.progress_bar_timer) |timer| {
            if (glib.Source.remove(timer) == 0) {
                log.warn("unable to remove progress bar timer", .{});
            }
            priv.progress_bar_timer = null;
        }

        if (priv.busy_report_timer) |timer| {
            _ = glib.Source.remove(timer);
            priv.busy_report_timer = null;
        }

        if (priv.idle_rechild) |v| {
            if (glib.Source.remove(v) == 0) {
                log.warn("unable to remove idle source", .{});
            }
            priv.idle_rechild = null;
        }

        if (priv.pending_horizontal_scroll_reset) |v| {
            if (glib.Source.remove(v) == 0) {
                log.warn("unable to remove pending horizontal scroll reset source", .{});
            }
            priv.pending_horizontal_scroll_reset = null;
        }

        // This works around a GTK double-free bug where if you bind
        // to a top-level template child, it frees twice if the widget is
        // also the root child of the template. By unsetting the child here,
        // we avoid the double-free.
        self.as(adw.Bin).setChild(null);

        // The viewer is freed with its web view, which the template teardown
        // below destroys; nothing may reach it through us after that - and it
        // must not call back into a pane that is going away.
        if (priv.viewer) |v| {
            v.owner = null;
            v.on_location_changed = null;
        }
        priv.viewer = null;

        // Its widgets go with the template; a click can no longer reach us.
        if (priv.banner) |b| b.owner = null;

        gtk.Widget.disposeTemplate(
            self.as(gtk.Widget),
            getGObjectType(),
        );

        gobject.Object.virtual_methods.dispose.call(
            Class.parent,
            self.as(Parent),
        );
    }

    fn finalize(self: *Self) callconv(.c) void {
        const alloc = Application.default().allocator();
        const priv = self.private();
        if (priv.core_surface) |v| {
            // Remove ourselves from the list of known surfaces in the app.
            // We do this before deinit in case a callback triggers
            // searching for this surface.
            Application.default().core().deleteSurface(self.rt());

            // NOTE: We must deinit the surface in the finalize call and NOT
            // the dispose call because the inspector widget relies on this
            // behavior with a weakRef to properly deactivate.

            // T3337: a pane freed while the app is NOT quitting was closed
            // by the user (its pane, tab or window, or `+close`), so an
            // agent-backed pane ends its session (CLOSE). A quit leaves the
            // default (DETACH): the session survives for the next launch.
            // A no-op for an exec pane.
            // T3400: a pane in-place recovery REPLACED is not a user close -
            // its session is the one its replacement just re-ATTACHed
            // (win32's `agent_recovery.sessionSpared` invariant).
            // T3563: a Disconnect's pin refuses that marking (`markSessionClose`).
            if (!Application.default().isQuitting()) self.markSessionClose();

            // Deinit the surface
            v.deinit();
            alloc.destroy(v);

            priv.core_surface = null;
        }
        // T3597: after the core surface sent its CLOSE/DETACH, so the last
        // pane off a remote link is what shuts it down.
        if (priv.remote_link) |l| {
            priv.remote_link = null;
            l.unref();
        }
        inline for (.{ "remote_working_directory", "remote_shell", "remote_command" }) |f| {
            if (@field(priv, f)) |v| alloc.free(v);
            @field(priv, f) = null;
        }
        if (priv.banner) |b| {
            b.destroy();
            priv.banner = null;
        }
        if (priv.rearrange_header) |h| {
            std.heap.c_allocator.destroy(h);
            priv.rearrange_header = null;
        }
        if (priv.grab_handle) |h| {
            std.heap.c_allocator.destroy(h);
            priv.grab_handle = null;
        }
        if (priv.banner_menu_target) |t| {
            std.heap.c_allocator.free(t);
            priv.banner_menu_target = null;
        }
        if (priv.mouse_hover_url) |v| {
            glib.free(@ptrCast(@constCast(v)));
            priv.mouse_hover_url = null;
        }
        if (priv.default_size) |v| {
            ext.boxedFree(Size, v);
            priv.default_size = null;
        }
        if (priv.font_size_request) |v| {
            glib.ext.destroy(v);
            priv.font_size_request = null;
        }
        if (priv.min_size) |v| {
            ext.boxedFree(Size, v);
            priv.min_size = null;
        }
        if (priv.pwd) |v| {
            glib.free(@ptrCast(@constCast(v)));
            priv.pwd = null;
        }
        if (priv.title) |v| {
            glib.free(@ptrCast(@constCast(v)));
            priv.title = null;
        }
        if (priv.title_override) |v| {
            glib.free(@ptrCast(@constCast(v)));
            priv.title_override = null;
        }
        if (priv.overrides.command) |c| {
            c.deinit(alloc);
            priv.overrides.command = null;
        }
        if (priv.overrides.working_directory) |wd| {
            alloc.free(wd);
            priv.overrides.working_directory = null;
        }
        freeEnv(alloc, priv.overrides.env);
        priv.overrides.env = &.{};
        if (priv.ipc_name) |v| {
            alloc.free(v);
            priv.ipc_name = null;
        }
        if (priv.restore_session_id) |v| {
            alloc.free(v);
            priv.restore_session_id = null;
        }
        if (priv.restore_snapshot) |v| {
            alloc.free(v);
            priv.restore_snapshot = null;
        }

        // Clean up key sequence and key table state
        for (priv.key_sequence.items) |s| alloc.free(s);
        priv.key_sequence.deinit(alloc);
        for (priv.key_tables.items) |s| alloc.free(s);
        priv.key_tables.deinit(alloc);

        gobject.Object.virtual_methods.finalize.call(
            Class.parent,
            self.as(Parent),
        );
    }

    //---------------------------------------------------------------
    // Properties

    /// Returns the title property without a copy.
    pub fn getTitle(self: *Self) ?[:0]const u8 {
        return self.private().title;
    }

    /// Returns the effective title: the user-overridden title if set,
    /// otherwise the terminal-set title.
    pub fn getEffectiveTitle(self: *Self) ?[:0]const u8 {
        const priv = self.private();
        return priv.title_override orelse priv.title;
    }

    /// Copies the effective title to the clipboard.
    pub fn copyTitleToClipboard(self: *Self) bool {
        const title = self.getEffectiveTitle() orelse return false;
        if (title.len == 0) return false;
        self.setClipboard(.standard, &.{.{
            .mime = "text/plain",
            .data = title,
        }}, false);
        return true;
    }

    /// Set the title for this surface, copies the value. This should always
    /// be the title as set by the terminal program, not any manually set
    /// title. For manually set titles see `setTitleOverride`.
    pub fn setTitle(self: *Self, title: ?[:0]const u8) void {
        const priv = self.private();
        if (priv.title) |v| glib.free(@ptrCast(@constCast(v)));
        priv.title = null;
        if (title) |v| priv.title = glib.ext.dupeZ(u8, v);
        self.as(gobject.Object).notifyByPspec(properties.title.impl.param_spec);
        self.syncHeaderTitle();
    }

    /// Overridden title. This will be generally be shown over the title
    /// unless this is unset (null).
    pub fn setTitleOverride(self: *Self, title: ?[:0]const u8) void {
        const priv = self.private();
        if (priv.title_override) |v| glib.free(@ptrCast(@constCast(v)));
        priv.title_override = null;
        if (title) |v| priv.title_override = glib.ext.dupeZ(u8, v);
        self.as(gobject.Object).notifyByPspec(properties.@"title-override".impl.param_spec);
        self.syncHeaderTitle();
    }

    /// How many times the terminal's size has changed (T3625, the
    /// `pane-stack` seam's `resizes`).
    pub fn sizeChanges(self: *Self) u32 {
        return self.private().size_changes;
    }

    /// Device pixels per layout pixel in the window this terminal was last
    /// drawn in: its GL area's last pixel size over its allocation. Null
    /// before it was ever sized (T3650: a parked workspace keeps the scale
    /// of the shared window, Mac `SurfaceView.backingSize`).
    pub fn pixelScale(self: *Self) ?f64 {
        const priv = self.private();
        const w = priv.gl_area.as(gtk.Widget).getWidth();
        if (w <= 0 or priv.size.width == 0) return null;
        return @as(f64, @floatFromInt(priv.size.width)) / @as(f64, @floatFromInt(w));
    }

    /// The terminal's grid (columns, rows), or null before it started.
    pub fn gridSize(self: *Self) ?struct { cols: u32, rows: u32 } {
        const core_surface = self.core() orelse return null;
        const g = core_surface.size.grid();
        return .{ .cols = g.columns, .rows = g.rows };
    }

    /// A parked workspace was just laid out by hand (T3650,
    /// `Workspaces.layoutParked`): no window draws it, so the GL area never
    /// emits `resize`. Give the terminal its new size from the allocation
    /// it was just given, at `scale` device pixels per layout pixel, the way
    /// `glareaResize` would - so the grid is already right when it is shown
    /// and the shell saw the change while parked. True when it changed.
    pub fn layoutParked(self: *Self, scale: f64) bool {
        const priv = self.private();
        const widget = priv.gl_area.as(gtk.Widget);
        const w = widget.getWidth();
        const h = widget.getHeight();
        if (w <= 0 or h <= 0) return false;
        const new_size: apprt.SurfaceSize = .{
            .width = @intFromFloat(@round(@as(f64, @floatFromInt(w)) * scale)),
            .height = @intFromFloat(@round(@as(f64, @floatFromInt(h)) * scale)),
        };
        if (priv.size.eql(&new_size)) return false;
        // Not started (made while parked: born parked, a split into a
        // parked workspace, a parked restore): start it now, at this size,
        // without a window (T3786) - the shell runs while parked, as on the
        // Mac. Should that fail, the first show starts it.
        const core_surface = priv.core_surface orelse return self.startUndrawn(new_size);
        priv.size = new_size;
        priv.size_changes +%= 1;
        core_surface.sizeCallback(new_size) catch |err| {
            log.warn("error in parked size callback err={}", .{err});
        };
        return true;
    }

    /// Ghoztty's stable pane id (T3335), minted once per surface.
    pub fn paneId(self: *Self) []const u8 {
        return &self.private().pane_id;
    }

    /// The pane's shell pid and tty (T3335, for `+list`), or zero/empty when
    /// it has not spawned. Reads the exec backend the way win32's
    /// `shellPid` does.
    pub fn shellInfo(self: *Self) struct { pid: i64 = 0, tty: []const u8 = "" } {
        const core_surface = self.core() orelse return .{};
        switch (core_surface.io.backend) {
            .exec => |*exec| {
                const pid: i64 = if (exec.subprocess.process) |process| switch (process) {
                    .fork_exec => |cmd| if (cmd.pid) |p| @intCast(p) else 0,
                    else => 0,
                } else 0;
                const tty: []const u8 = if (exec.subprocess.pty) |*pty|
                    pty.getProcessInfo(.tty_name) orelse ""
                else
                    "";
                return .{ .pid = pid, .tty = tty };
            },
            // T3337: an agent-hosted pane's shell is the agent's child, so
            // its pid and tty are the ones the agent reported (OPENED/ATTACHED,
            // published for the local agent only) - what keeps `+list` and
            // its `--tty=$(tty)` self-lookup answering for persistent panes.
            .remote => |*remote| {
                const pid = remote.child_pid.load(.acquire);
                return .{
                    .pid = if (pid > 0) pid else 0,
                    .tty = remote.getProcessInfo(.tty_name) orelse "",
                };
            },
        }
    }

    /// Returns the pwd property without a copy.
    pub fn getPwd(self: *Self) ?[:0]const u8 {
        return self.private().pwd;
    }

    /// Set the pwd for this surface, copies the value.
    pub fn setPwd(self: *Self, pwd: ?[:0]const u8) void {
        const priv = self.private();
        if (priv.pwd) |v| glib.free(@ptrCast(@constCast(v)));
        priv.pwd = null;
        if (pwd) |v| priv.pwd = glib.ext.dupeZ(u8, v);
        self.as(gobject.Object).notifyByPspec(properties.pwd.impl.param_spec);
        // A banner's `./` links resolve against this directory (T3339).
        if (priv.banner) |b| {
            self.syncBannerPaths(b);
            b.cwdChanged();
        }
    }

    /// Returns the focus state of this surface.
    pub fn getFocused(self: *Self) bool {
        return self.private().focused;
    }

    /// Change the configuration for this surface.
    pub fn setConfig(self: *Self, config: *Config) void {
        const priv = self.private();
        if (priv.config) |c| c.unref();
        priv.config = config.ref();
        self.as(gobject.Object).notifyByPspec(properties.config.impl.param_spec);
    }

    /// Return the default size, if set.
    pub fn getDefaultSize(self: *Self) ?*Size {
        const priv = self.private();
        return priv.default_size;
    }

    /// Set the default size for a window that contains this surface.
    /// This is up to the embedding widget to respect this. Generally, only
    /// the first surface in a window respects this.
    pub fn setDefaultSize(self: *Self, size: Size) void {
        const priv = self.private();
        if (priv.default_size) |v| ext.boxedFree(
            Size,
            v,
        );
        priv.default_size = ext.boxedCopy(
            Size,
            &size,
        );
        self.as(gobject.Object).notifyByPspec(properties.@"default-size".impl.param_spec);
    }

    /// Estimate and set the initial window size from config and font metrics.
    /// This can be called before the core surface exists to set up the window
    /// size before presenting. This is an estimate because it does not take
    /// into account any padding that may need to be added to the window.
    pub fn estimateInitialSize(self: *Self) void {
        const priv: *Private = self.private();
        const config_obj = priv.config orelse return;
        const config = config_obj.get();

        // Both dimensions must be configured
        if (config.@"window-height" <= 0 or config.@"window-width" <= 0) return;

        const app = Application.default();
        const alloc = app.allocator();

        // Get content scale and compute DPI
        const content_scale = self.getContentScale();
        const x_dpi = content_scale.x * font.face.default_dpi;
        const y_dpi = content_scale.y * font.face.default_dpi;

        const font_size: font.face.DesiredSize = .{
            .points = config.@"font-size",
            .xdpi = @intFromFloat(x_dpi),
            .ydpi = @intFromFloat(y_dpi),
        };

        // Get font grid for cell metrics
        var derived_config = font.SharedGridSet.DerivedConfig.init(alloc, config) catch return;
        defer derived_config.deinit();

        const font_grid_key, const font_grid = app.core().font_grid_set.ref(
            &derived_config,
            font_size,
        ) catch return;
        defer app.core().font_grid_set.deref(font_grid_key);

        const cell = font_grid.cellSize();

        const width = @max(CoreSurface.min_window_width_cells, config.@"window-width") * cell.width;
        const height = @max(CoreSurface.min_window_height_cells, config.@"window-height") * cell.height;
        const width_f32: f32 = @floatFromInt(width);
        const height_f32: f32 = @floatFromInt(height);

        const final_width: u32 = @intFromFloat(@ceil(width_f32 / content_scale.x));
        const final_height: u32 = @intFromFloat(@ceil(height_f32 / content_scale.y));

        self.setDefaultSize(.{ .width = final_width, .height = final_height });
    }

    /// Get the key sequence list. Full transfer.
    fn getKeySequence(self: *Self) ?*ext.StringList {
        const priv = self.private();
        const alloc = Application.default().allocator();
        return ext.StringList.create(alloc, priv.key_sequence.items) catch null;
    }

    /// Get the key table list. Full transfer.
    fn getKeyTable(self: *Self) ?*ext.StringList {
        const priv = self.private();
        const alloc = Application.default().allocator();
        return ext.StringList.create(alloc, priv.key_tables.items) catch null;
    }

    /// Return the min size, if set.
    pub fn getMinSize(self: *Self) ?*Size {
        const priv = self.private();
        return priv.min_size;
    }

    /// Set the min size for a window that contains this surface.
    /// This is up to the embedding widget to respect this. Generally, only
    /// the first surface in a window respects this.
    pub fn setMinSize(self: *Self, size: Size) void {
        const priv = self.private();
        if (priv.min_size) |v| ext.boxedFree(
            Size,
            v,
        );
        priv.min_size = ext.boxedCopy(
            Size,
            &size,
        );
        self.as(gobject.Object).notifyByPspec(properties.@"min-size".impl.param_spec);
    }

    pub fn getMouseShape(self: *Self) terminal.MouseShape {
        return self.private().mouse_shape;
    }

    pub fn setMouseShape(self: *Self, shape: terminal.MouseShape) void {
        const priv = self.private();
        priv.mouse_shape = shape;
        self.as(gobject.Object).notifyByPspec(properties.@"mouse-shape".impl.param_spec);
    }

    pub fn getMouseHidden(self: *Self) bool {
        return self.private().mouse_hidden;
    }

    pub fn setMouseHidden(self: *Self, hidden: bool) void {
        const priv = self.private();
        priv.mouse_hidden = hidden;
        self.as(gobject.Object).notifyByPspec(properties.@"mouse-hidden".impl.param_spec);
    }

    pub fn setMouseHoverUrl(self: *Self, url: ?[:0]const u8) void {
        const priv = self.private();
        if (priv.mouse_hover_url) |v| glib.free(@ptrCast(@constCast(v)));
        priv.mouse_hover_url = null;
        if (url) |v| priv.mouse_hover_url = glib.ext.dupeZ(u8, v);
        self.as(gobject.Object).notifyByPspec(properties.@"mouse-hover-url".impl.param_spec);
    }

    pub fn getBellRinging(self: *Self) bool {
        return self.private().bell_ringing;
    }

    pub fn setBellRinging(self: *Self, ringing: bool) void {
        // Prevent duplicate change notifications if the signals we emit
        // in this function cause this state to change again.
        self.as(gobject.Object).freezeNotify();
        defer self.as(gobject.Object).thawNotify();

        // Logic around bell reaction happens on every event even if we're
        // already in the ringing state.
        if (ringing) self.ringBell();

        // Property change only happens on actual state change
        const priv = self.private();
        if (priv.bell_ringing == ringing) return;
        priv.bell_ringing = ringing;
        self.as(gobject.Object).notifyByPspec(properties.@"bell-ringing".impl.param_spec);
    }

    pub fn setError(self: *Self, v: bool) void {
        const priv = self.private();
        priv.@"error" = v;
        self.as(gobject.Object).notifyByPspec(properties.@"error".impl.param_spec);
    }

    pub fn setSearchActive(self: *Self, active: bool, needle: [:0]const u8) void {
        const priv = self.private();
        var value = gobject.ext.Value.newFrom(active);
        defer value.unset();
        gobject.Object.setProperty(
            priv.search_overlay.as(gobject.Object),
            SearchOverlay.properties.active.name,
            &value,
        );

        if (!std.mem.eql(u8, needle, "")) {
            priv.search_overlay.setSearchContents(needle);
        }

        if (active) {
            priv.search_overlay.grabFocus();
        }
    }

    pub fn setSearchTotal(self: *Self, total: ?usize) void {
        self.private().search_overlay.setSearchTotal(total);
    }

    pub fn setSearchSelected(self: *Self, selected: ?usize) void {
        self.private().search_overlay.setSearchSelected(selected);
    }

    fn propConfig(
        self: *Self,
        _: *gobject.ParamSpec,
        _: ?*anyopaque,
    ) callconv(.c) void {
        const priv = self.private();
        const config = if (priv.config) |c| c.get() else return;

        // resize-overlay-duration
        {
            const ms = config.@"resize-overlay-duration".asMilliseconds();
            var value = gobject.ext.Value.newFrom(ms);
            defer value.unset();
            gobject.Object.setProperty(
                priv.resize_overlay.as(gobject.Object),
                "duration",
                &value,
            );
        }

        // resize-overlay-position
        {
            const hv: struct {
                gtk.Align, // halign
                gtk.Align, // valign
            } = switch (config.@"resize-overlay-position") {
                .center => .{ .center, .center },
                .@"top-left" => .{ .start, .start },
                .@"top-right" => .{ .end, .start },
                .@"top-center" => .{ .center, .start },
                .@"bottom-left" => .{ .start, .end },
                .@"bottom-right" => .{ .end, .end },
                .@"bottom-center" => .{ .center, .end },
            };

            var halign = gobject.ext.Value.newFrom(hv[0]);
            defer halign.unset();
            var valign = gobject.ext.Value.newFrom(hv[1]);
            defer valign.unset();
            gobject.Object.setProperty(
                priv.resize_overlay.as(gobject.Object),
                "overlay-halign",
                &halign,
            );
            gobject.Object.setProperty(
                priv.resize_overlay.as(gobject.Object),
                "overlay-valign",
                &valign,
            );
        }
    }

    fn propError(
        self: *Self,
        _: *gobject.ParamSpec,
        _: ?*anyopaque,
    ) callconv(.c) void {
        const priv = self.private();
        if (priv.@"error") {
            // Ensure we have an opaque background. The window will NOT set
            // this if we have transparency set and we need an opaque
            // background for the error message to be readable.
            self.as(gtk.Widget).addCssClass("background");
        } else {
            // Regardless of transparency setting, we remove the background
            // CSS class from this widget. Parent widgets will set it
            // appropriately (see window.zig for example).
            self.as(gtk.Widget).removeCssClass("background");
        }

        // We need to set our child property on an idle tick, because the
        // error property can be triggered by signals that are in the middle
        // of widget mapping and changing our child during that time
        // results in a hard gtk crash.
        if (priv.idle_rechild == null) priv.idle_rechild = glib.idleAdd(
            onIdleRechild,
            self,
        );
    }

    fn onIdleRechild(ud: ?*anyopaque) callconv(.c) c_int {
        const self: *Self = @ptrCast(@alignCast(ud orelse return 0));
        const priv = self.private();
        priv.idle_rechild = null;
        if (priv.@"error") {
            self.as(adw.Bin).setChild(priv.error_page.as(gtk.Widget));
        } else {
            self.as(adw.Bin).setChild(priv.terminal_page.as(gtk.Widget));
        }
        return 0;
    }

    fn propMouseHoverUrl(
        self: *Self,
        _: *gobject.ParamSpec,
        _: ?*anyopaque,
    ) callconv(.c) void {
        const priv = self.private();
        const visible = if (priv.mouse_hover_url) |v| v.len > 0 else false;
        priv.url_left.as(gtk.Widget).setVisible(if (visible) 1 else 0);
    }

    fn propMouseHidden(
        self: *Self,
        _: *gobject.ParamSpec,
        _: ?*anyopaque,
    ) callconv(.c) void {
        const priv = self.private();

        // Typing hides the pointer, and the grab handle with it (T3709).
        if (priv.grab_handle) |g| g.refresh();

        // If we're hidden we set it to "none"
        if (priv.mouse_hidden) {
            self.as(gtk.Widget).setCursorFromName("none");
            return;
        }

        // If we're not hidden we just trigger the mouse shape
        // prop notification to handle setting the proper mouse shape.
        self.propMouseShape(undefined, null);
    }

    fn propMouseShape(
        self: *Self,
        _: *gobject.ParamSpec,
        _: ?*anyopaque,
    ) callconv(.c) void {
        const priv = self.private();

        // If our mouse should be hidden currently then we don't
        // do anything.
        if (priv.mouse_hidden) return;

        const name: [:0]const u8 = switch (priv.mouse_shape) {
            .default => "default",
            .help => "help",
            .pointer => "pointer",
            .context_menu => "context-menu",
            .progress => "progress",
            .wait => "wait",
            .cell => "cell",
            .crosshair => "crosshair",
            .text => "text",
            .vertical_text => "vertical-text",
            .alias => "alias",
            .copy => "copy",
            .no_drop => "no-drop",
            .move => "move",
            .not_allowed => "not-allowed",
            .grab => "grab",
            .grabbing => "grabbing",
            .all_scroll => "all-scroll",
            .col_resize => "col-resize",
            .row_resize => "row-resize",
            .n_resize => "n-resize",
            .e_resize => "e-resize",
            .s_resize => "s-resize",
            .w_resize => "w-resize",
            .ne_resize => "ne-resize",
            .nw_resize => "nw-resize",
            .se_resize => "se-resize",
            .sw_resize => "sw-resize",
            .ew_resize => "ew-resize",
            .ns_resize => "ns-resize",
            .nesw_resize => "nesw-resize",
            .nwse_resize => "nwse-resize",
            .zoom_in => "zoom-in",
            .zoom_out => "zoom-out",
        };

        // Set our new cursor.
        self.as(gtk.Widget).setCursorFromName(name.ptr);
    }

    fn vadjValueChanged(adj: *gtk.Adjustment, self: *Self) callconv(.c) void {
        // This will trigger for every single pixel change in the adjustment,
        // but our core surface handles the noise from this so that identical
        // rows are cheap.
        const core_surface = self.core() orelse return;
        const row: usize = @intFromFloat(@round(adj.getValue()));
        _ = core_surface.performBindingAction(.{ .scroll_to_row = row }) catch |err| {
            log.err("error performing scroll_to_row action err={}", .{err});
        };
    }

    fn propVAdjustment(
        self: *Self,
        _: *gobject.ParamSpec,
        _: ?*anyopaque,
    ) callconv(.c) void {
        const priv = self.private();

        // When vadjustment is first set, we setup the signal group lazily.
        // This makes it so that if we don't use scrollbars, we never
        // pay the memory cost of this.
        const group: *gobject.SignalGroup = priv.vadj_signal_group orelse group: {
            const group = gobject.SignalGroup.new(gtk.Adjustment.getGObjectType());
            group.connect(
                "value-changed",
                @ptrCast(&vadjValueChanged),
                self,
            );

            priv.vadj_signal_group = group;
            break :group group;
        };

        // Setup our signal group target
        group.setTarget(if (priv.vadj) |v| v.as(gobject.Object) else null);
    }

    /// Handle bell features that need to happen every time a BEL is received
    /// Currently this is audio and system but this could change in the future.
    fn ringBell(self: *Self) void {
        const priv = self.private();

        // Emit the signal
        signals.bell.impl.emit(
            self,
            null,
            .{},
            null,
        );

        // Activate actions if they exist
        _ = self.as(gtk.Widget).activateAction("tab.ring-bell", null);
        _ = self.as(gtk.Widget).activateAction("win.ring-bell", null);

        const config = if (priv.config) |c| c.get() else return;

        // Do our sound
        if (config.@"bell-features".audio) audio: {
            const config_path = config.@"bell-audio-path" orelse break :audio;
            const path, const required = switch (config_path) {
                .optional => |path| .{ path, false },
                .required => |path| .{ path, true },
            };

            const volume = std.math.clamp(
                config.@"bell-audio-volume",
                0.0,
                1.0,
            );

            const media_file = media.fromFilename(path) orelse break :audio;
            media.playMediaFile(media_file, volume, required);
        }
    }

    //---------------------------------------------------------------
    // Gtk.Scrollable interface implementation

    pub fn getHAdjustment(self: *Self) ?*gtk.Adjustment {
        return self.private().hadj;
    }

    pub fn setHAdjustment(self: *Self, adj_: ?*gtk.Adjustment) void {
        self.as(gobject.Object).freezeNotify();
        defer self.as(gobject.Object).thawNotify();
        self.as(gobject.Object).notifyByPspec(properties.hadjustment.impl.param_spec);

        const priv = self.private();
        if (priv.hadj) |old| {
            old.as(gobject.Object).unref();
            priv.hadj = null;
        }

        const adj = adj_ orelse return;
        _ = adj.as(gobject.Object).ref();
        priv.hadj = adj;
    }

    fn getHAdjustmentValue(self: *Self, value: *gobject.Value) void {
        gobject.ext.Value.set(value, self.getHAdjustment());
    }

    fn setHAdjustmentValue(self: *Self, value: *const gobject.Value) void {
        self.setHAdjustment(gobject.ext.Value.get(value, ?*gtk.Adjustment));
    }

    pub fn getVAdjustment(self: *Self) ?*gtk.Adjustment {
        return self.private().vadj;
    }

    pub fn setVAdjustment(self: *Self, adj_: ?*gtk.Adjustment) void {
        self.as(gobject.Object).freezeNotify();
        defer self.as(gobject.Object).thawNotify();
        self.as(gobject.Object).notifyByPspec(properties.vadjustment.impl.param_spec);

        const priv = self.private();

        if (priv.vadj) |old| {
            old.as(gobject.Object).unref();
            priv.vadj = null;
        }

        const adj = adj_ orelse return;
        _ = adj.as(gobject.Object).ref();
        priv.vadj = adj;
    }

    fn getVAdjustmentValue(self: *Self, value: *gobject.Value) void {
        gobject.ext.Value.set(value, self.getVAdjustment());
    }

    fn setVAdjustmentValue(self: *Self, value: *const gobject.Value) void {
        self.setVAdjustment(gobject.ext.Value.get(value, ?*gtk.Adjustment));
    }

    //---------------------------------------------------------------
    // Signal Handlers

    pub fn actionPromptTitle(
        _: *gio.SimpleAction,
        _: ?*glib.Variant,
        self: *Self,
    ) callconv(.c) void {
        const surface = self.core() orelse return;
        _ = surface.performBindingAction(.prompt_surface_title) catch |err| {
            log.warn("unable to perform prompt title action err={}", .{err});
        };
    }

    pub fn actionNotifyOnNextCommandFinish(
        action: *gio.SimpleAction,
        _: ?*glib.Variant,
        _: *Self,
    ) callconv(.c) void {
        const state = action.as(gio.Action).getState() orelse glib.Variant.newBoolean(@intFromBool(false));
        defer state.unref();
        const bool_variant_type = glib.ext.VariantType.newFor(bool);
        defer bool_variant_type.free();
        if (state.isOfType(bool_variant_type) == 0) return;
        const value = state.getBoolean() != 0;
        action.setState(glib.Variant.newBoolean(@intFromBool(!value)));
    }

    fn childExitedClose(
        _: *ChildExited,
        self: *Self,
    ) callconv(.c) void {
        // This closes the surface with no confirmation.
        self.close();
    }

    fn contextMenuClosed(
        _: *gtk.PopoverMenu,
        self: *Self,
    ) callconv(.c) void {
        // When the context menu closes, it moves focus back to the tab
        // bar if there are tabs. That's not correct. We need to grab it
        // on the surface.
        self.grabFocus();
    }

    fn inspectorWeakNotify(
        ud: ?*anyopaque,
        _: *gobject.Object,
    ) callconv(.c) void {
        const self: *Self = @ptrCast(@alignCast(ud orelse return));
        const priv = self.private();
        priv.inspector = null;
    }

    fn dtDrop(
        _: *gtk.DropTarget,
        value: *gobject.Value,
        _: f64,
        _: f64,
        self: *Self,
    ) callconv(.c) c_int {
        const alloc = Application.default().allocator();

        if (ext.gValueHolds(value, gdk.FileList.getGObjectType())) {
            var stream: std.Io.Writer.Allocating = .init(alloc);
            defer stream.deinit();

            var shell_escape_writer: internal_os.ShellEscapeWriter = .init(&stream.writer);
            const writer = &shell_escape_writer.writer;

            const list: ?*glib.SList = list: {
                const unboxed = value.getBoxed() orelse return 0;
                const fl: *gdk.FileList = @ptrCast(@alignCast(unboxed));
                break :list fl.getFiles();
            };
            defer if (list) |v| v.free();

            {
                var current: ?*glib.SList = list;
                while (current) |item| : (current = item.f_next) {
                    const file: *gio.File = @ptrCast(@alignCast(item.f_data orelse continue));
                    const path = file.getPath() orelse continue;
                    const slice = std.mem.span(path);
                    defer glib.free(path);

                    writer.writeAll(slice) catch |err| {
                        log.err("unable to write path to buffer: {}", .{err});
                        continue;
                    };
                    writer.writeAll("\n") catch |err| {
                        log.err("unable to write to buffer: {}", .{err});
                        continue;
                    };
                }
            }

            const string = stream.toOwnedSliceSentinel(0) catch |err| {
                log.err("unable to convert to a slice: {}", .{err});
                return 0;
            };
            defer alloc.free(string);
            Clipboard.paste(self, string);
            return 1;
        }

        if (ext.gValueHolds(value, gio.File.getGObjectType())) {
            const object = value.getObject() orelse return 0;
            const file = gobject.ext.cast(gio.File, object) orelse return 0;
            const path = file.getPath() orelse return 0;
            var stream: std.Io.Writer.Allocating = .init(alloc);
            defer stream.deinit();

            var shell_escape_writer: internal_os.ShellEscapeWriter = .init(&stream.writer);
            const writer = &shell_escape_writer.writer;
            writer.writeAll(std.mem.span(path)) catch |err| {
                log.err("unable to write path to buffer: {}", .{err});
                return 0;
            };
            writer.writeAll("\n") catch |err| {
                log.err("unable to write to buffer: {}", .{err});
                return 0;
            };

            const string = stream.toOwnedSliceSentinel(0) catch |err| {
                log.err("unable to convert to a slice: {}", .{err});
                return 0;
            };
            defer alloc.free(string);
            return 1;
        }

        if (ext.gValueHolds(value, gobject.ext.types.string)) {
            if (value.getString()) |string| {
                Clipboard.paste(self, std.mem.span(string));
            }
            return 1;
        }

        return 1;
    }

    fn ecKeyPressed(
        ec_key: *gtk.EventControllerKey,
        keyval: c_uint,
        keycode: c_uint,
        gtk_mods: gdk.ModifierType,
        self: *Self,
    ) callconv(.c) c_int {
        return @intFromBool(self.keyEvent(
            .press,
            ec_key,
            keyval,
            keycode,
            gtk_mods,
        ));
    }

    fn ecKeyReleased(
        ec_key: *gtk.EventControllerKey,
        keyval: c_uint,
        keycode: c_uint,
        state: gdk.ModifierType,
        self: *Self,
    ) callconv(.c) void {
        _ = self.keyEvent(
            .release,
            ec_key,
            keyval,
            keycode,
            state,
        );
    }

    fn ecFocusEnter(_: *gtk.EventControllerFocus, self: *Self) callconv(.c) void {
        self.updateFocus(true);
    }

    fn ecFocusLeave(_: *gtk.EventControllerFocus, self: *Self) callconv(.c) void {
        self.updateFocus(false);
    }

    /// Start this surface unfocused: it is being opened beside the focused
    /// pane without taking the focus (a CLI `+split` without `--focus`).
    /// A surface otherwise starts "focused" and relies on a focus-leave to
    /// clear it, which a pane that never had focus never gets (T3367).
    /// Whether the tree this pane is in is split (dims it while unfocused).
    /// Pushed by the tree on every rebuild rather than bound to it (T3615):
    /// a pane can move to another tab's tree, and a binding to the old tree
    /// would go on driving it from there.
    pub fn isSplit(self: *Self) bool {
        return self.private().is_split;
    }

    pub fn setIsSplit(self: *Self, v: bool) void {
        const priv = self.private();
        if (priv.is_split == v) return;
        priv.is_split = v;
        self.as(gobject.Object).notifyByPspec(properties.@"is-split".impl.param_spec);
    }

    pub fn startUnfocused(self: *Self) void {
        const priv = self.private();
        if (!priv.focused) return;
        if (priv.core_surface != null) return self.updateFocus(false);
        // Before the core exists its init applies `priv.focused`.
        priv.focused = false;
        self.as(gobject.Object).notifyByPspec(properties.focused.impl.param_spec);
    }

    fn updateFocus(self: *Self, focused: bool) void {
        const priv = self.private();
        priv.focused = focused;

        const ctx = priv.im_context.as(gtk.IMContext);
        if (focused) ctx.focusIn() else ctx.focusOut();

        _ = glib.idleAddOnce(idleFocus, self.ref());
        self.as(gobject.Object).notifyByPspec(properties.focused.impl.param_spec);

        // Bell stops ringing as soon as we gain focus
        if (focused) self.setBellRinging(false);
    }

    /// The focus callback must be triggered on an idle loop source because
    /// there are actions within libghostty callbacks (such as showing close
    /// confirmation dialogs) that can trigger focus loss and cause a deadlock
    /// because the lock may be held during the callback.
    ///
    /// Userdata should be a `*Surface`. This will unref once.
    fn idleFocus(ud: ?*anyopaque) callconv(.c) void {
        const self: *Self = @ptrCast(@alignCast(ud orelse return));
        defer self.unref();

        const priv = self.private();
        const surface = priv.core_surface orelse return;
        surface.focusCallback(priv.focused) catch |err| {
            log.warn("error in focus callback err={}", .{err});
        };
    }

    fn gcMouseDown(
        gesture: *gtk.GestureClick,
        _: c_int,
        x: f64,
        y: f64,
        self: *Self,
    ) callconv(.c) void {
        const event = gesture.as(gtk.EventController).getCurrentEvent() orelse return;

        // Bell stops ringing if any mouse button is pressed.
        self.setBellRinging(false);

        // Get our surface. If we don't have one, ignore this.
        const priv = self.private();
        const core_surface = priv.core_surface orelse return;

        // If we don't have focus, grab it.
        const gl_area_widget = priv.gl_area.as(gtk.Widget);
        const had_focus = gl_area_widget.hasFocus() != 0;
        if (!had_focus) {
            _ = gl_area_widget.grabFocus();
        }

        // Report the event
        const button = translateMouseButton(gesture.as(gtk.GestureSingle).getCurrentButton());

        // If this click is only transitioning split focus, suppress it so
        // it doesn't get forwarded to the terminal as a mouse event.
        if (!had_focus and button == .left) {
            priv.suppress_left_mouse_release = true;
            return;
        }

        if (button == .middle and !priv.gtk_enable_primary_paste) {
            return;
        }

        const consumed = consumed: {
            const gtk_mods = event.getModifierState();
            const mods = gtk_key.translateMods(gtk_mods);
            break :consumed core_surface.mouseButtonCallback(
                .press,
                button,
                mods,
            ) catch |err| err: {
                log.warn("error in key callback err={}", .{err});
                break :err false;
            };
        };

        // If a right click isn't consumed, mouseButtonCallback selects the hovered
        // word and returns false. We can use this to handle the context menu
        // opening under normal scenarios.
        if (!consumed and button == .right) {
            signals.menu.impl.emit(
                self,
                null,
                .{},
                null,
            );

            const rect: gdk.Rectangle = .{
                .f_x = @intFromFloat(x),
                .f_y = @intFromFloat(y),
                .f_width = 1,
                .f_height = 1,
            };

            const popover = priv.context_menu.as(gtk.Popover);
            popover.setPointingTo(&rect);
            popover.popup();
        }
    }

    fn gcMouseUp(
        gesture: *gtk.GestureClick,
        _: c_int,
        _: f64,
        _: f64,
        self: *Self,
    ) callconv(.c) void {
        const event = gesture.as(gtk.EventController).getCurrentEvent() orelse return;

        const priv = self.private();
        const surface = priv.core_surface orelse return;
        const gtk_mods = event.getModifierState();
        const button = translateMouseButton(gesture.as(gtk.GestureSingle).getCurrentButton());

        if (button == .left and priv.suppress_left_mouse_release) {
            priv.suppress_left_mouse_release = false;
            return;
        }

        if (button == .middle and !priv.gtk_enable_primary_paste) {
            return;
        }

        const mods = gtk_key.translateMods(gtk_mods);
        const consumed = surface.mouseButtonCallback(
            .release,
            button,
            mods,
        ) catch |err| {
            log.warn("error in key callback err={}", .{err});
            return;
        };

        // Trigger the on-screen keyboard if we have no selection,
        // and that the mouse event hasn't been intercepted by the callback.
        //
        // It's better to do this here rather than within the core callback
        // since we have direct access to the underlying gdk.Event here.
        if (!consumed and button == .left and !surface.hasSelection()) {
            if (!self.showOnScreenKeyboard(event)) {
                log.warn("failed to activate the on-screen keyboard", .{});
            }
        }
    }

    fn ecMouseMotion(
        ec: *gtk.EventControllerMotion,
        x: f64,
        y: f64,
        self: *Self,
    ) callconv(.c) void {
        const event = ec.as(gtk.EventController).getCurrentEvent() orelse return;
        const priv = self.private();

        const scaled = self.scaledCoordinates(x, y);
        const pos: apprt.CursorPos = .{
            .x = @floatCast(scaled.x),
            .y = @floatCast(scaled.y),
        };

        // There seem to be at least two cases where GTK issues a mouse motion
        // event without the cursor actually moving:
        // 1. GLArea is resized under the mouse. This has the unfortunate
        //    side effect of causing focus to potentially change when
        //    `focus-follows-mouse` is enabled.
        // 2. The window title is updated. This can cause the mouse to unhide
        //    incorrectly when hide-mouse-when-typing is enabled.
        // To prevent incorrect behavior, we'll only grab focus and
        // continue with callback logic if the cursor has actually moved.
        const is_cursor_still = @abs(priv.cursor_pos.x - pos.x) < 1 and
            @abs(priv.cursor_pos.y - pos.y) < 1;
        if (is_cursor_still) return;

        // If we don't have focus, and we want it, grab it.
        if (priv.config) |config| {
            const gl_area_widget = priv.gl_area.as(gtk.Widget);
            if (gl_area_widget.hasFocus() == 0 and
                config.get().@"focus-follows-mouse")
            {
                _ = gl_area_widget.grabFocus();
            }
        }

        // Our pos changed, update
        priv.cursor_pos = pos;

        // Notify the callback
        if (priv.core_surface) |surface| {
            const gtk_mods = event.getModifierState();
            const mods = gtk_key.translateMods(gtk_mods);
            surface.cursorPosCallback(priv.cursor_pos, mods) catch |err| {
                log.warn("error in cursor pos callback err={}", .{err});
            };
        }
    }

    fn ecMouseLeave(
        ec_motion: *gtk.EventControllerMotion,
        self: *Self,
    ) callconv(.c) void {
        const event = ec_motion.as(gtk.EventController).getCurrentEvent() orelse return;

        // Get our modifiers
        const priv = self.private();
        if (priv.core_surface) |surface| {
            // If we have a core surface then we can send the cursor pos
            // callback with an invalid position to indicate the mouse left.
            const gtk_mods = event.getModifierState();
            const mods = gtk_key.translateMods(gtk_mods);
            surface.cursorPosCallback(
                .{ .x = -1, .y = -1 },
                mods,
            ) catch |err| {
                log.warn("error in cursor pos callback err={}", .{err});
                return;
            };
        }
    }

    fn ecMouseScrollVerticalPrecisionBegin(
        _: *gtk.EventControllerScroll,
        self: *Self,
    ) callconv(.c) void {
        self.private().precision_scroll = true;
    }

    fn ecMouseScrollVerticalPrecisionEnd(
        _: *gtk.EventControllerScroll,
        self: *Self,
    ) callconv(.c) void {
        self.private().precision_scroll = false;
    }

    fn ecMouseScrollVertical(
        _: *gtk.EventControllerScroll,
        x: f64,
        y: f64,
        self: *Self,
    ) callconv(.c) c_int {
        const priv: *Private = self.private();
        const surface = priv.core_surface orelse return 0;

        // Multiply precision scrolls by 10 to get a better response from
        // touchpad scrolling
        const multiplier: f64 = if (priv.precision_scroll) 10.0 else 1.0;
        const scroll_mods: input.ScrollMods = .{
            .precision = priv.precision_scroll,
        };

        const scaled = self.scaledCoordinates(x, y);
        surface.scrollCallback(
            // We invert because we apply natural scrolling to the values.
            // This behavior has existed for years without Linux users complaining
            // but I suspect we'll have to make this configurable in the future
            // or read a system setting.
            scaled.x * -1 * multiplier,
            scaled.y * -1 * multiplier,
            scroll_mods,
        ) catch |err| {
            log.warn("error in scroll callback err={}", .{err});
            return 0;
        };

        return 1;
    }

    fn ecMouseScrollHorizontal(
        ec: *gtk.EventControllerScroll,
        x: f64,
        _: f64,
        self: *Self,
    ) callconv(.c) c_int {
        const priv: *Private = self.private();

        switch (ec.getUnit()) {
            .surface => {},
            .wheel => return @intFromBool(false),
            else => return @intFromBool(false),
        }

        priv.pending_horizontal_scroll += x;

        if (@abs(priv.pending_horizontal_scroll) < 120) {
            if (priv.pending_horizontal_scroll_reset) |v| {
                _ = glib.Source.remove(v);
                priv.pending_horizontal_scroll_reset = null;
            }
            priv.pending_horizontal_scroll_reset = glib.timeoutAdd(500, ecMouseScrollHorizontalReset, self);
            return @intFromBool(true);
        }

        _ = self.as(gtk.Widget).activateAction(
            if (priv.pending_horizontal_scroll < 0.0)
                "tab.next-page"
            else
                "tab.previous-page",
            null,
        );

        if (priv.pending_horizontal_scroll_reset) |v| {
            _ = glib.Source.remove(v);
            priv.pending_horizontal_scroll_reset = null;
        }

        priv.pending_horizontal_scroll = 0.0;

        return @intFromBool(true);
    }

    fn ecMouseScrollHorizontalReset(ud: ?*anyopaque) callconv(.c) c_int {
        const self: *Self = @ptrCast(@alignCast(ud orelse return @intFromBool(glib.SOURCE_REMOVE)));
        const priv: *Private = self.private();
        priv.pending_horizontal_scroll = 0.0;
        priv.pending_horizontal_scroll_reset = null;
        return @intFromBool(glib.SOURCE_REMOVE);
    }

    fn imPreeditStart(
        _: *gtk.IMMulticontext,
        self: *Self,
    ) callconv(.c) void {
        // log.warn("GTKIM: preedit start", .{});

        // Start our composing state for the input method and reset our
        // input buffer to empty.
        const priv = self.private();
        priv.im_composing = true;
        priv.im_len = 0;
    }

    fn imPreeditChanged(
        ctx: *gtk.IMMulticontext,
        self: *Self,
    ) callconv(.c) void {
        const priv = self.private();

        // Any preedit change should mark that we're composing. Its possible this
        // is false using fcitx5-hangul and typing "dkssud<space>" ("안녕"). The
        // second "s" results in a "commit" for "안" which sets composing to false,
        // but then immediately sends a preedit change for the next symbol. With
        // composing set to false we won't commit this text. Therefore, we must
        // ensure it is set here.
        priv.im_composing = true;

        // We can't set our preedit on our surface unless we're realized.
        // We do this now because we want to still keep our input method
        // state coherent.
        const surface = priv.core_surface orelse return;

        // Get our pre-edit string that we'll use to show the user.
        var buf: [*:0]u8 = undefined;
        ctx.as(gtk.IMContext).getPreeditString(
            &buf,
            null,
            null,
        );
        defer glib.free(buf);
        const str = std.mem.sliceTo(buf, 0);

        // Update our preedit state in Ghostty core
        // log.warn("GTKIM: preedit change str={s}", .{str});
        surface.preeditCallback(str) catch |err| {
            log.warn(
                "error in preedit callback err={}",
                .{err},
            );
        };
    }

    fn imPreeditEnd(
        _: *gtk.IMMulticontext,
        self: *Self,
    ) callconv(.c) void {
        // log.warn("GTKIM: preedit end", .{});

        // End our composing state for GTK, allowing us to commit the text.
        const priv = self.private();
        priv.im_composing = false;

        // End our preedit state in Ghostty core
        const surface = priv.core_surface orelse return;
        surface.preeditCallback(null) catch |err| {
            log.warn("error in preedit callback err={}", .{err});
        };
    }

    fn imCommit(
        _: *gtk.IMMulticontext,
        bytes: [*:0]u8,
        self: *Self,
    ) callconv(.c) void {
        const priv = self.private();
        const str = std.mem.sliceTo(bytes, 0);

        // log.debug("GTKIM: input commit composing={} keyevent={} str={s}", .{
        //     self.im_composing,
        //     self.in_keyevent,
        //     str,
        // });

        // We need to handle commit specially if we're in a key event.
        // Specifically, GTK will send us a commit event for basic key
        // encodings like "a" (on a US layout keyboard). We don't want
        // to treat this as IME committed text because we want to associate
        // it with a key event (i.e. "a" key press).
        switch (priv.in_keyevent) {
            // If we're not in a key event then this commit is from
            // some other source (i.e. on-screen keyboard, tablet, etc.)
            // and we want to commit the text to the core surface.
            .false => {},

            // If we're in a composing state and in a key event then this
            // key event is resulting in a commit of multiple keypresses
            // and we don't want to encode it alongside the keypress.
            .composing => {},

            // If we're not composing then this commit is just a normal
            // key encoding and we want our key event to handle it so
            // that Ghostty can be aware of the key event alongside
            // the text.
            .not_composing => {
                if (str.len > priv.im_buf.len) {
                    log.warn("not enough buffer space for input method commit", .{});
                    return;
                }

                // Copy our committed text to the buffer
                @memcpy(priv.im_buf[0..str.len], str);
                priv.im_len = @intCast(str.len);

                // log.debug("input commit len={}", .{priv.im_len});
                return;
            },
        }

        // If we reach this point from above it means we're composing OR
        // not in a keypress. In either case, we want to commit the text
        // given to us because that's what GTK is asking us to do. If we're
        // not in a keypress it means that this commit came via a non-keyboard
        // event (i.e. on-screen keyboard, tablet of some kind, etc.).

        // Committing ends composing state
        priv.im_composing = false;

        // We can't set our preedit on our surface unless we're realized.
        // We do this now because we want to still keep our input method
        // state coherent.
        if (priv.core_surface) |surface| {
            // End our preedit state. Well-behaved input methods do this for us
            // by triggering a preedit-end event but some do not (ibus 1.5.29).
            surface.preeditCallback(null) catch |err| {
                log.warn("error in preedit callback err={}", .{err});
            };

            // Send the text to the core surface, associated with no key (an
            // invalid key, which should produce no PTY encoding).
            _ = surface.keyCallback(.{
                .action = .press,
                .key = .unidentified,
                .mods = .{},
                .consumed_mods = .{},
                .composing = false,
                .utf8 = str,
            }) catch |err| {
                log.warn("error in key callback err={}", .{err});
            };
        }
    }

    fn glareaRealize(
        _: *gtk.GLArea,
        self: *Self,
    ) callconv(.c) void {
        log.debug("realize", .{});

        // Make the GL area current so we can detect any OpenGL errors. If
        // we have errors here we can't render and we switch to the error
        // state.
        const priv = self.private();
        // A viewer pane's GL area is hidden and never meant to start a
        // terminal (T3411).
        if (priv.viewer != null) return;
        priv.gl_area.makeCurrent();
        if (priv.gl_area.getError()) |err| {
            log.warn("failed to make GL context current: {s}", .{err.f_message orelse "(no message)"});
            log.warn("this error is almost always due to a library, driver, or GTK issue", .{});
            log.warn("this is a common cause of this issue: https://ghostty.org/docs/help/gtk-opengl-context", .{});
            self.setError(true);
            return;
        }

        // If we already have an initialized surface then we notify it.
        // If we don't, we'll initialize it on the first resize so we have
        // our proper initial dimensions.
        if (priv.core_surface) |v| realize: {
            v.renderer.displayRealized() catch |err| {
                log.warn("core displayRealized failed err={}", .{err});
                break :realize;
            };

            self.redraw();
        }

        // Setup our input method. We do this here because this will
        // create a strong reference back to ourself and we want to be
        // able to release that in unrealize.
        priv.im_context.as(gtk.IMContext).setClientWidget(self.as(gtk.Widget));
    }

    fn glareaUnrealize(
        gl_area: *gtk.GLArea,
        self: *Self,
    ) callconv(.c) void {
        log.debug("unrealize", .{});

        // Notify our core surface
        const priv = self.private();
        if (priv.core_surface) |surface| {
            // There is no guarantee that our GLArea context is current
            // when unrealize is emitted, so we need to make it current.
            gl_area.makeCurrent();
            if (gl_area.getError()) |err| {
                // I don't know a scenario this can happen, but it means
                // we probably leaked memory because displayUnrealized
                // below frees resources that aren't specifically OpenGL
                // related. I didn't make the OpenGL renderer handle this
                // scenario because I don't know if its even possible
                // under valid circumstances, so let's log.
                log.warn(
                    "gl_area_make_current failed in unrealize msg={s}",
                    .{err.f_message orelse "(no message)"},
                );
                log.warn("OpenGL resources and memory likely leaked", .{});
                return;
            }

            surface.renderer.displayUnrealized();
        }

        // Unset our input method
        priv.im_context.as(gtk.IMContext).setClientWidget(null);
    }

    fn glareaRender(
        _: *gtk.GLArea,
        _: *gdk.GLContext,
        self: *Self,
    ) callconv(.c) c_int {
        // If we don't have a surface then we failed to initialize for
        // some reason and there's nothing to draw to the GLArea.
        const priv = self.private();
        const surface = priv.core_surface orelse return 1;

        const t0 = monoNs();
        defer priv.draw_stats.recordDraw(t0, monoNs() -| t0);
        if (comptime build_config.is_debug) testDrawDelay();
        surface.renderer.drawFrame(true) catch |err| {
            log.warn("failed to draw frame err={}", .{err});
            return 0;
        };

        return 1;
    }

    /// `GHOZTTY_TEST_DRAW_DELAY_MS` (debug builds; T3792's negative control
    /// in `test/linux/resize-frame-cost.sh`): sleep that long in every draw,
    /// so the measurement can be shown to see a slow frame.
    fn testDrawDelay() void {
        const S = struct {
            var ms: ?u64 = null;
        };
        const ms = S.ms orelse blk: {
            const v = std.posix.getenv("GHOZTTY_TEST_DRAW_DELAY_MS") orelse "0";
            const parsed = std.fmt.parseInt(u64, v, 10) catch 0;
            S.ms = parsed;
            break :blk parsed;
        };
        if (ms > 0) std.Thread.sleep(ms * std.time.ns_per_ms);
    }

    /// Monotonic ns for `draw_stats` (T3792); 0 when the clock is unavailable.
    fn monoNs() u64 {
        const ts = std.posix.clock_gettime(.MONOTONIC) catch return 0;
        return @as(u64, @intCast(ts.sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.nsec));
    }

    fn glareaResize(
        gl_area: *gtk.GLArea,
        width: c_int,
        height: c_int,
        self: *Self,
    ) callconv(.c) void {
        // Some debug output to help understand what GTK is telling us.
        {
            const widget = gl_area.as(gtk.Widget);
            const scale_factor = widget.getScaleFactor();
            const window_scale_factor = scale: {
                const root = widget.getRoot() orelse break :scale 0;
                const gtk_native = root.as(gtk.Native);
                const gdk_surface = gtk_native.getSurface() orelse break :scale 0;
                break :scale gdk_surface.getScaleFactor();
            };

            log.debug("gl resize width={} height={} scale={} window_scale={}", .{
                width,
                height,
                scale_factor,
                window_scale_factor,
            });
        }

        // Store our cached size
        const priv = self.private();

        const new_size: apprt.SurfaceSize = .{
            .width = @intCast(width),
            .height = @intCast(height),
        };
        const changed = !priv.size.eql(&new_size);
        priv.size = new_size;
        if (changed) priv.size_changes +%= 1;

        // If our surface is realize, we send callbacks.
        if (priv.core_surface) |surface| {
            // We also update the content scale because there is no signal for
            // content scale change and it seems to trigger a resize event.
            surface.contentScaleCallback(self.getContentScale()) catch |err| {
                log.warn("error in content scale callback err={}", .{err});
            };

            if (changed) {
                const t0 = monoNs();
                defer priv.draw_stats.recordResize(monoNs() -| t0);
                surface.sizeCallback(new_size) catch |err| {
                    log.warn("error in size callback err={}", .{err});
                };
                // Setup our resize overlay if configured
                self.resizeOverlaySchedule();
            }

            return;
        }

        // If we don't have a surface, then we initialize it - unless this is
        // a viewer pane, which never has one (T3411).
        if (priv.viewer != null) return;
        self.initSurface() catch |err| {
            log.warn("surface failed to initialize err={}", .{err});
        };
    }

    const InitError = Allocator.Error || error{
        GLAreaError,
        SurfaceError,
    };

    fn initSurface(self: *Self) InitError!void {
        const priv: *Private = self.private();
        assert(priv.core_surface == null);
        const gl_area = priv.gl_area;

        // We need to make the context current so we can call GL functions.
        // This is required for all surface operations.
        gl_area.makeCurrent();
        if (gl_area.getError()) |err| {
            log.warn("failed to make GL context current: {s}", .{err.f_message orelse "(no message)"});
            log.warn("this error is usually due to a driver or gtk bug", .{});
            log.warn("this is a common cause of this issue: https://gitlab.gnome.org/GNOME/gtk/-/issues/4950", .{});
            return error.GLAreaError;
        }

        try self.initCoreSurface();
    }

    // A display-level (surfaceless) GL context, for starting a terminal no
    // window draws (T3786). Declared directly: the context is GDK's own and
    // these are its stable C entry points.
    extern fn gdk_display_create_gl_context(display: *gdk.Display, err: ?*?*glib.Error) ?*gdk.GLContext;
    extern fn gdk_gl_context_set_allowed_apis(ctx: *gdk.GLContext, apis: c_uint) void;
    extern fn gdk_gl_context_realize(ctx: *gdk.GLContext, err: ?*?*glib.Error) c_int;
    extern fn gdk_gl_context_make_current(ctx: *gdk.GLContext) void;
    extern fn gdk_gl_context_clear_current() void;
    /// `GDK_GL_API_GL`: desktop GL, what the GL area's `allowed-apis: gl` asks.
    const gdk_gl_api_gl: c_uint = 1 << 0;

    /// Start the terminal of a pane no window draws (T3786): a pane made in
    /// a parked workspace (single-window mode) is out of every window, so
    /// its GL area never realizes or resizes and `glareaResize` - the usual
    /// start - never comes. Mac starts the terminal there anyway
    /// (aWorkspaceParkedFromBirthStaysQuiet: it runs, it does not draw), and
    /// so does this: the renderer is initialized under a surfaceless GL
    /// context of the display, at `size` (the parked layout's pixel size),
    /// and its GPU resources are released again at once - exactly the state
    /// of a pane whose GL area was unrealized (moved between windows), so
    /// the GL area's realize on first show rebuilds them in its own context
    /// (`displayRealized`). The shell, pty and grid are live from here on.
    /// False when it could not start (no surfaceless GL here); the pane then
    /// starts on first show, as before.
    /// Start the terminal of a pane in a tab that is not on show (T3805): a
    /// relaunch's stash re-stashes it before it was ever realized, so it
    /// would otherwise never start until restored by hand. The same undrawn
    /// start as a parked pane; false when it could not, and it then starts
    /// on first show.
    pub fn startHidden(self: *Self, size: apprt.SurfaceSize) bool {
        return self.startUndrawn(size);
    }

    fn startUndrawn(self: *Self, size: apprt.SurfaceSize) bool {
        const priv = self.private();
        if (priv.core_surface != null) return true;
        if (priv.viewer != null) return false;
        // The negative control of `test/linux/window-workspace-layout.sh`
        // (NEGATIVE=2): debug builds only, the pre-T3786 start on first show.
        if (comptime build_config.is_debug) {
            if (std.posix.getenv("GHOZTTY_DEBUG_NO_PARKED_START") != null) return false;
        }

        const display = self.as(gtk.Widget).getDisplay();
        var err: ?*glib.Error = null;
        const ctx = gdk_display_create_gl_context(display, &err) orelse {
            log.warn("parked start: no surfaceless GL context: {s}; the terminal starts when shown", .{
                if (err) |e| std.mem.span(e.f_message orelse "(no message)") else "(no error)",
            });
            if (err) |e| e.free();
            return false;
        };
        defer ctx.unref();
        gdk_gl_context_set_allowed_apis(ctx, gdk_gl_api_gl);
        if (gdk_gl_context_realize(ctx, &err) == 0) {
            log.warn("parked start: the surfaceless GL context did not realize: {s}; the terminal starts when shown", .{
                if (err) |e| std.mem.span(e.f_message orelse "(no message)") else "(no error)",
            });
            if (err) |e| e.free();
            return false;
        }
        gdk_gl_context_make_current(ctx);
        defer gdk_gl_context_clear_current();

        priv.size = size;
        priv.size_changes +%= 1;
        self.initCoreSurface() catch |e| {
            log.warn("parked start: surface failed to initialize err={}", .{e});
            return false;
        };
        // The GPU resources were made in a context no draw will ever use:
        // give them back now, so the first show's realize builds its own.
        if (priv.core_surface) |s| s.renderer.displayUnrealized();
        log.info("parked start: pane={s} started undrawn at {d}x{d}", .{
            self.paneId(), size.width, size.height,
        });
        return true;
    }

    fn initCoreSurface(self: *Self) InitError!void {
        const priv: *Private = self.private();
        assert(priv.core_surface == null);

        const app = Application.default();
        const alloc = app.allocator();

        // Make our pointer to store our surface
        const surface = try alloc.create(CoreSurface);
        errdefer alloc.destroy(surface);

        // Add ourselves to the list of surfaces on the app.
        try app.core().addSurface(self.rt());
        errdefer app.core().deleteSurface(self.rt());

        // Initialize our surface configuration.
        var config = try apprt.surface.newConfig(
            app.core(),
            priv.config.?.get(),
            priv.context,
        );
        defer config.deinit();

        // T3594: a restored pane is what the last run left, not what this
        // launch asked for, so it must not take the launch's `-e` - core
        // gives `initial-command` to whichever surface realizes first, and
        // a restored pane realizing before the `-e` window used to eat it
        // (the command never ran; the pane took its title over a fresh
        // shell). The `-e` window carries the command as its own override.
        if (priv.restored) config.@"initial-command" = null;

        // T3597: a remote machine's pane runs only what was asked of THAT
        // machine. The launch's `-e` and any local command name binaries
        // here; an explicit remote command is forwarded in the OPEN, marked
        // explicit the way win32's is (`wait-after-command`).
        if (priv.remote_link != null) {
            config.@"initial-command" = null;
            config.command = null;
            if (priv.remote_command) |cmd| {
                config.command = .{ .shell = try config.arenaAlloc().dupeZ(u8, cmd) };
                config.@"wait-after-command" = true;
            }
        } else if (priv.overrides.command) |c| {
            config.command = try c.clone(config._arena.?.allocator());
            // T3337: an IPC `--command`/`-e` was asked for, so an
            // agent-backed pane forwards it in the OPEN rather than dropping
            // it for the agent's default shell (core `command_explicit`).
            config.@"_command-explicit" = true;
        }
        if (priv.overrides.working_directory) |wd| {
            const config_alloc = config.arenaAlloc();
            var wd_val: configpkg.WorkingDirectory = .{ .path = try config_alloc.dupe(u8, wd) };
            try wd_val.finalize(config_alloc);
            config.@"working-directory" = wd_val;
        }

        // T3335: bake the pane's identity and THIS app's IPC socket into the
        // pane's environment, the way the Mac (`environmentVariables`) and
        // win32 (`Surface.init`, T113/T118) do - so a CLI run inside the pane
        // drives this instance, whatever `ghoztty` on $PATH is, and knows
        // which pane is asking. Through the config's `env` overrides, the one
        // seam the exec backend applies last.
        {
            const carena = config.arenaAlloc();
            const id_kv = try std.fmt.allocPrint(carena, "{s}={s}", .{
                internal_os.ipc_client.caller_pane_env, self.paneId(),
            });
            config.env.parseCLI(carena, id_kv) catch |err| {
                log.warn("pane id env bake failed err={}", .{err});
            };
            if (app.rt().ipcEndpoint()) |endpoint| {
                const kv = try std.fmt.allocPrint(carena, "{s}={s}", .{
                    apprt.ipc.socket_env, endpoint,
                });
                config.env.parseCLI(carena, kv) catch |err| {
                    log.warn("ipc endpoint env bake failed err={}", .{err});
                };
            }
            // T3370: what the IPC verb that opened this pane asked for
            // (`--env`, the pane and window names), the Mac's
            // `environmentVariables` and win32's `Overrides.env`.
            for (priv.overrides.env) |kv| {
                config.env.parseCLI(carena, kv) catch |err| {
                    log.warn("ipc env override bake failed err={}", .{err});
                };
            }
        }

        // Properties that can impact surface init
        if (priv.font_size_request) |size| config.@"font-size" = size.points;
        if (priv.pwd) |pwd| {
            const config_alloc = config.arenaAlloc();
            var wd_val: configpkg.WorkingDirectory = .{ .path = try config_alloc.dupe(u8, pwd) };
            try wd_val.finalize(config_alloc);
            config.@"working-directory" = wd_val;
        }

        // Initialize the surface
        surface.init(
            alloc,
            &config,
            app.core(),
            app.rt(),
            &priv.rt_surface,
        ) catch |err| {
            log.warn("failed to initialize surface err={}", .{err});
            return error.SurfaceError;
        };
        errdefer surface.deinit();

        // Store it!
        priv.core_surface = surface;

        // A tint asked for before the terminal existed (T3382): an IPC
        // `--color` on a new window or split, or a split's inherited tint.
        if (priv.background_tint) |rgb| applyTintToCore(surface, rgb);

        // T3571: a terminal made in a window nobody can see (or a tab that
        // is not selected) starts hidden rather than building its first
        // frames for nobody.
        self.syncSeen();

        // Emit the signal that we initialized the surface.
        Surface.signals.init.impl.emit(
            self,
            null,
            .{},
            null,
        );

        self.updateFocus(priv.focused);
    }

    fn resizeOverlaySchedule(self: *Self) void {
        const priv = self.private();
        const surface = priv.core_surface orelse return;

        // Only show the resize overlay if its enabled
        const config = if (priv.config) |c| c.get() else return;
        switch (config.@"resize-overlay") {
            .always, .@"after-first" => {},
            .never => return,
        }

        // If we have resize overlays enabled, setup an idler
        // to show that. We do this in an idle tick because doing it
        // during the resize results in flickering.
        var buf: [32]u8 = undefined;
        priv.resize_overlay.setLabel(text: {
            const grid_size = surface.size.grid();
            break :text std.fmt.bufPrintZ(
                &buf,
                "{d} x {d}",
                .{
                    grid_size.columns,
                    grid_size.rows,
                },
            ) catch |err| err: {
                log.warn("unable to format text: {}", .{err});
                break :err "";
            };
        });
        priv.resize_overlay.schedule();
    }

    fn ecUrlMouseEnter(
        _: *gtk.EventControllerMotion,
        _: f64,
        _: f64,
        self: *Self,
    ) callconv(.c) void {
        const priv = self.private();
        const right = priv.url_right.as(gtk.Widget);
        right.setVisible(1);
    }

    fn ecUrlMouseLeave(
        _: *gtk.EventControllerMotion,
        self: *Self,
    ) callconv(.c) void {
        const priv = self.private();
        const right = priv.url_right.as(gtk.Widget);
        right.setVisible(0);
    }

    fn titleDialogSet(
        _: *TitleDialog,
        title_ptr: [*:0]const u8,
        self: *Self,
    ) callconv(.c) void {
        const title = std.mem.span(title_ptr);
        self.setTitleOverride(if (title.len == 0) null else title);
    }

    fn searchStop(_: *SearchOverlay, self: *Self) callconv(.c) void {
        const surface = self.core() orelse return;
        _ = surface.performBindingAction(.end_search) catch |err| {
            log.warn("unable to perform end_search action err={}", .{err});
        };
        _ = self.private().gl_area.as(gtk.Widget).grabFocus();
    }

    fn searchChanged(_: *SearchOverlay, needle: ?[*:0]const u8, self: *Self) callconv(.c) void {
        const surface = self.core() orelse return;
        _ = surface.performBindingAction(.{ .search = std.mem.sliceTo(needle orelse "", 0) }) catch |err| {
            log.warn("unable to perform search action err={}", .{err});
        };
    }

    fn searchNextMatch(_: *SearchOverlay, self: *Self) callconv(.c) void {
        const surface = self.core() orelse return;
        _ = surface.performBindingAction(.{ .navigate_search = .next }) catch |err| {
            log.warn("unable to perform navigate_search action err={}", .{err});
        };
    }

    fn searchPreviousMatch(_: *SearchOverlay, self: *Self) callconv(.c) void {
        const surface = self.core() orelse return;
        _ = surface.performBindingAction(.{ .navigate_search = .previous }) catch |err| {
            log.warn("unable to perform navigate_search action err={}", .{err});
        };
    }

    const C = Common(Self, Private);
    pub const as = C.as;
    pub const ref = C.ref;
    pub const refSink = C.refSink;
    pub const unref = C.unref;
    const private = C.private;

    pub const Class = extern struct {
        parent_class: Parent.Class,
        var parent: *Parent.Class = undefined;
        pub const Instance = Self;

        fn init(class: *Class) callconv(.c) void {
            gobject.ext.ensureType(ResizeOverlay);
            gobject.ext.ensureType(SearchOverlay);
            gobject.ext.ensureType(KeyStateOverlay);
            gobject.ext.ensureType(ChildExited);
            gtk.Widget.Class.setTemplateFromResource(
                class.as(gtk.Widget.Class),
                comptime gresource.blueprint(.{
                    .major = 1,
                    .minor = 2,
                    .name = "surface",
                }),
            );

            // Bindings
            class.bindTemplateChildPrivate("gl_area", .{});
            class.bindTemplateChildPrivate("url_left", .{});
            class.bindTemplateChildPrivate("url_right", .{});
            class.bindTemplateChildPrivate("child_exited_overlay", .{});
            class.bindTemplateChildPrivate("context_menu", .{});
            class.bindTemplateChildPrivate("error_page", .{});
            class.bindTemplateChildPrivate("progress_bar_overlay", .{});
            class.bindTemplateChildPrivate("resize_overlay", .{});
            class.bindTemplateChildPrivate("search_overlay", .{});
            class.bindTemplateChildPrivate("key_state_overlay", .{});
            class.bindTemplateChildPrivate("terminal_page", .{});
            class.bindTemplateChildPrivate("drop_target", .{});
            class.bindTemplateChildPrivate("im_context", .{});

            // Template Callbacks
            class.bindTemplateCallback("focus_enter", &ecFocusEnter);
            class.bindTemplateCallback("focus_leave", &ecFocusLeave);
            class.bindTemplateCallback("key_pressed", &ecKeyPressed);
            class.bindTemplateCallback("key_released", &ecKeyReleased);
            class.bindTemplateCallback("mouse_down", &gcMouseDown);
            class.bindTemplateCallback("mouse_up", &gcMouseUp);
            class.bindTemplateCallback("mouse_motion", &ecMouseMotion);
            class.bindTemplateCallback("mouse_leave", &ecMouseLeave);
            class.bindTemplateCallback("scroll_vertical", &ecMouseScrollVertical);
            class.bindTemplateCallback("scroll_vertical_begin", &ecMouseScrollVerticalPrecisionBegin);
            class.bindTemplateCallback("scroll_vertical_end", &ecMouseScrollVerticalPrecisionEnd);
            class.bindTemplateCallback("scroll_horizontal", &ecMouseScrollHorizontal);
            class.bindTemplateCallback("drop", &dtDrop);
            class.bindTemplateCallback("gl_realize", &glareaRealize);
            class.bindTemplateCallback("gl_unrealize", &glareaUnrealize);
            class.bindTemplateCallback("gl_render", &glareaRender);
            class.bindTemplateCallback("gl_resize", &glareaResize);
            class.bindTemplateCallback("im_preedit_start", &imPreeditStart);
            class.bindTemplateCallback("im_preedit_changed", &imPreeditChanged);
            class.bindTemplateCallback("im_preedit_end", &imPreeditEnd);
            class.bindTemplateCallback("im_commit", &imCommit);
            class.bindTemplateCallback("url_mouse_enter", &ecUrlMouseEnter);
            class.bindTemplateCallback("url_mouse_leave", &ecUrlMouseLeave);
            class.bindTemplateCallback("child_exited_close", &childExitedClose);
            class.bindTemplateCallback("context_menu_closed", &contextMenuClosed);
            class.bindTemplateCallback("notify_config", &propConfig);
            class.bindTemplateCallback("notify_error", &propError);
            class.bindTemplateCallback("notify_mouse_hover_url", &propMouseHoverUrl);
            class.bindTemplateCallback("notify_mouse_hidden", &propMouseHidden);
            class.bindTemplateCallback("notify_mouse_shape", &propMouseShape);
            class.bindTemplateCallback("notify_vadjustment", &propVAdjustment);
            class.bindTemplateCallback("should_border_be_shown", &closureShouldBorderBeShown);
            class.bindTemplateCallback("should_unfocused_split_be_shown", &closureShouldUnfocusedSplitBeShown);
            class.bindTemplateCallback("search_stop", &searchStop);
            class.bindTemplateCallback("search_changed", &searchChanged);
            class.bindTemplateCallback("search_next_match", &searchNextMatch);
            class.bindTemplateCallback("search_previous_match", &searchPreviousMatch);

            // Properties
            gobject.ext.registerProperties(class, &.{
                properties.@"bell-ringing".impl,
                properties.config.impl,
                properties.@"child-exited".impl,
                properties.@"default-size".impl,
                properties.@"error".impl,
                properties.@"font-size-request".impl,
                properties.focused.impl,
                properties.@"key-sequence".impl,
                properties.@"key-table".impl,
                properties.@"min-size".impl,
                properties.@"mouse-shape".impl,
                properties.@"mouse-hidden".impl,
                properties.@"mouse-hover-url".impl,
                properties.pwd.impl,
                properties.title.impl,
                properties.@"title-override".impl,
                properties.zoom.impl,
                properties.@"is-split".impl,
                properties.readonly.impl,

                // For Gtk.Scrollable
                properties.hadjustment.impl,
                properties.vadjustment.impl,
                properties.@"hscroll-policy".impl,
                properties.@"vscroll-policy".impl,
            });

            // Signals
            signals.bell.impl.register(.{});
            signals.@"close-request".impl.register(.{});
            signals.@"clipboard-read".impl.register(.{});
            signals.@"clipboard-write".impl.register(.{});
            signals.init.impl.register(.{});
            signals.menu.impl.register(.{});
            signals.@"present-request".impl.register(.{});
            signals.@"toggle-fullscreen".impl.register(.{});
            signals.@"toggle-maximize".impl.register(.{});

            // Virtual methods
            gobject.Object.virtual_methods.dispose.implement(class, &dispose);
            gobject.Object.virtual_methods.finalize.implement(class, &finalize);
            gtk.Widget.virtual_methods.snapshot.implement(class, &snapshot);
        }

        pub const as = C.Class.as;
        pub const bindTemplateChildPrivate = C.Class.bindTemplateChildPrivate;
        pub const bindTemplateCallback = C.Class.bindTemplateCallback;
    };

    /// Simple dimensions struct for the surface used by various properties.
    pub const Size = extern struct {
        width: u32,
        height: u32,

        pub const getGObjectType = gobject.ext.defineBoxed(
            Size,
            .{ .name = "GhosttySurfaceSize" },
        );
    };
};

/// The state of the key event while we're doing IM composition.
/// See gtkKeyPressed for detailed descriptions.
pub const IMKeyEvent = enum {
    /// Not in a key event.
    false,

    /// In a key event but im_composing was either true or false
    /// prior to the calling IME processing. This is important to
    /// work around different input methods calling commit and
    /// preedit end in a different order.
    composing,
    not_composing,
};

fn translateMouseButton(button: c_uint) input.MouseButton {
    return switch (button) {
        1 => .left,
        2 => .middle,
        3 => .right,
        4 => .four,
        5 => .five,
        6 => .six,
        7 => .seven,
        8 => .eight,
        9 => .nine,
        10 => .ten,
        11 => .eleven,
        else => .unknown,
    };
}

/// A namespace for our clipboard-related functions so Surface isn't SO large.
const Clipboard = struct {
    /// Set the clipboard contents.
    pub fn set(
        self: *Surface,
        clipboard_type: apprt.Clipboard,
        contents: []const apprt.ClipboardContent,
        confirm: bool,
    ) void {
        const priv = self.private();

        // Grab our plaintext content for use in confirmation dialogs
        // and signals. We always expect one to exist.
        const text: [:0]const u8 = for (contents) |content| {
            if (std.mem.eql(u8, content.mime, "text/plain")) {
                break content.data;
            }
        } else return;

        // If no confirmation is necessary, set the clipboard.
        if (!confirm) {
            const clipboard = get(
                priv.gl_area.as(gtk.Widget),
                clipboard_type,
            ) orelse return;

            const alloc = Application.default().allocator();
            if (alloc.alloc(*gdk.ContentProvider, contents.len)) |providers| {
                // Note: we don't need to unref the individual providers
                // because new_union takes ownership of them.
                defer alloc.free(providers);

                for (contents, 0..) |content, i| {
                    const bytes = glib.Bytes.new(content.data.ptr, content.data.len);
                    defer bytes.unref();
                    if (std.mem.eql(u8, content.mime, "text/plain")) {
                        // Add an explicit UTF-8 encoding parameter to the
                        // text/plain type. The default charset when there is
                        // none is ASCII, and lots of things look for UTF-8
                        // specifically.
                        // The specs are not clear about the order here, but
                        // some clients apparently pick the first match in the
                        // order we set here then garble up bare 'text/plain'
                        // with non-ASCII UTF-8 content, so offer UTF-8 first.
                        //
                        // Note that under X11, GTK automatically adds the
                        // UTF8_STRING atom when this is present.
                        const text_provider_atoms = [_][:0]const u8{
                            "text/plain;charset=utf-8",
                            "text/plain",
                        };
                        var text_providers: [text_provider_atoms.len]*gdk.ContentProvider = undefined;
                        for (text_provider_atoms, 0..) |atom, j| {
                            const provider = gdk.ContentProvider.newForBytes(atom, bytes);
                            text_providers[j] = provider;
                        }
                        const text_union = gdk.ContentProvider.newUnion(
                            &text_providers,
                            text_providers.len,
                        );
                        providers[i] = text_union;
                    } else {
                        const provider = gdk.ContentProvider.newForBytes(content.mime, bytes);
                        providers[i] = provider;
                    }
                }

                const all = gdk.ContentProvider.newUnion(providers.ptr, providers.len);
                defer all.unref();
                _ = clipboard.setContent(all);
            } else |_| {
                // If we fail to alloc, we can at least set the text content.
                clipboard.setText(text);
            }

            Surface.signals.@"clipboard-write".impl.emit(
                self,
                null,
                .{ clipboard_type, text.ptr },
                null,
            );

            return;
        }

        showClipboardConfirmation(
            self,
            .{ .osc_52_write = clipboard_type },
            text,
        );
    }

    /// Request data from the clipboard (read the clipboard). This
    /// completes asynchronously and will call the `completeClipboardRequest`
    /// core surface API when done.
    ///
    /// Returns true if the request was started, false if the clipboard
    /// doesn't contain text (allowing performable keybinds to pass through).
    pub fn request(
        self: *Surface,
        clipboard_type: apprt.Clipboard,
        state: apprt.ClipboardRequest,
    ) Allocator.Error!bool {
        // Get our requested clipboard
        const clipboard = get(
            self.private().gl_area.as(gtk.Widget),
            clipboard_type,
        ) orelse return false;

        // For paste requests, check if clipboard has text format available.
        // This is a synchronous check that allows performable keybinds to
        // pass through when the clipboard contains non-text content (e.g., images).
        if (state == .paste) {
            const formats = clipboard.getFormats();
            if (formats.containGtype(gobject.ext.types.string) == 0) {
                log.debug("clipboard has no text format, not starting paste request", .{});
                return false;
            }
        }

        // Allocate our userdata
        const alloc = Application.default().allocator();
        const ud = try alloc.create(Request);
        errdefer alloc.destroy(ud);
        ud.* = .{
            // Important: we ref self here so that we can't free memory
            // while we have an outstanding clipboard read.
            .self = self.ref(),
            .state = state,
        };
        errdefer self.unref();

        // Read
        clipboard.readTextAsync(
            null,
            clipboardReadText,
            ud,
        );

        return true;
    }

    /// Paste explicit text directly into the surface, regardless of the
    /// actual clipboard contents.
    pub fn paste(
        self: *Surface,
        text: [:0]const u8,
    ) void {
        if (text.len == 0) return;

        const surface = self.private().core_surface orelse return;
        surface.completeClipboardRequest(
            .paste,
            text,
            false,
        ) catch |err| switch (err) {
            error.UnsafePaste,
            error.UnauthorizedPaste,
            => {
                showClipboardConfirmation(
                    self,
                    .paste,
                    text,
                );
                return;
            },

            else => {
                log.warn(
                    "failed to complete clipboard request err={}",
                    .{err},
                );
                return;
            },
        };
    }

    /// Get the specific type of clipboard for a widget.
    fn get(
        widget: *gtk.Widget,
        clipboard: apprt.Clipboard,
    ) ?*gdk.Clipboard {
        return switch (clipboard) {
            .standard => widget.getClipboard(),
            .selection, .primary => widget.getPrimaryClipboard(),
        };
    }

    fn showClipboardConfirmation(
        self: *Surface,
        req: apprt.ClipboardRequest,
        str: [:0]const u8,
    ) void {
        // Build a text buffer for our contents
        const contents_buf: *gtk.TextBuffer = .new(null);
        defer contents_buf.unref();
        contents_buf.insertAtCursor(str, @intCast(str.len));

        // Confirm
        const dialog = gobject.ext.newInstance(
            ClipboardConfirmationDialog,
            .{
                .request = &req,
                .@"can-remember" = switch (req) {
                    .osc_52_read, .osc_52_write => true,
                    .paste => false,
                },
                .@"clipboard-contents" = contents_buf,
            },
        );

        _ = ClipboardConfirmationDialog.signals.confirm.connect(
            dialog,
            *Surface,
            clipboardConfirmationConfirm,
            self,
            .{},
        );
        _ = ClipboardConfirmationDialog.signals.deny.connect(
            dialog,
            *Surface,
            clipboardConfirmationDeny,
            self,
            .{},
        );

        dialog.present(self.as(gtk.Widget));
    }

    fn clipboardConfirmationConfirm(
        dialog: *ClipboardConfirmationDialog,
        remember: bool,
        self: *Surface,
    ) callconv(.c) void {
        const priv = self.private();
        const surface = priv.core_surface orelse return;
        const req = dialog.getRequest() orelse return;

        // Handle remember
        if (remember) switch (req.*) {
            .osc_52_read => surface.config.clipboard_read = .allow,
            .osc_52_write => surface.config.clipboard_write = .allow,
            .paste => {},
        };

        // Get our text
        const text_buf = dialog.getClipboardContents() orelse return;
        var text_val = gobject.ext.Value.new(?[:0]const u8);
        defer text_val.unset();
        gobject.Object.getProperty(
            text_buf.as(gobject.Object),
            "text",
            &text_val,
        );
        const text = gobject.ext.Value.get(
            &text_val,
            ?[:0]const u8,
        ) orelse return;

        surface.completeClipboardRequest(
            req.*,
            text,
            true,
        ) catch |err| {
            log.warn("failed to complete clipboard request: {}", .{err});
        };
    }

    fn clipboardConfirmationDeny(
        dialog: *ClipboardConfirmationDialog,
        remember: bool,
        self: *Surface,
    ) callconv(.c) void {
        const priv = self.private();
        const surface = priv.core_surface orelse return;
        const req = dialog.getRequest() orelse return;

        // Handle remember
        if (remember) switch (req.*) {
            .osc_52_read => surface.config.clipboard_read = .deny,
            .osc_52_write => surface.config.clipboard_write = .deny,
            .paste => @panic("paste should not be able to be remembered"),
        };
    }

    fn clipboardReadText(
        source: ?*gobject.Object,
        res: *gio.AsyncResult,
        ud: ?*anyopaque,
    ) callconv(.c) void {
        const clipboard = gobject.ext.cast(
            gdk.Clipboard,
            source orelse return,
        ) orelse return;
        const req: *Request = @ptrCast(@alignCast(ud orelse return));

        const alloc = Application.default().allocator();
        defer alloc.destroy(req);

        const self = req.self;
        defer self.unref();

        var gerr: ?*glib.Error = null;
        const cstr_ = clipboard.readTextFinish(res, &gerr);
        if (gerr) |err| {
            defer err.free();
            log.warn(
                "failed to read clipboard err={s}",
                .{err.f_message orelse "(no message)"},
            );
            return;
        }
        const cstr = cstr_ orelse return;
        defer glib.free(cstr);
        const str = std.mem.sliceTo(cstr, 0);

        const surface = self.private().core_surface orelse return;
        surface.completeClipboardRequest(
            req.state,
            str,
            false,
        ) catch |err| switch (err) {
            error.UnsafePaste,
            error.UnauthorizedPaste,
            => {
                showClipboardConfirmation(
                    self,
                    req.state,
                    str,
                );
                return;
            },

            else => {
                log.warn(
                    "failed to complete clipboard request err={}",
                    .{err},
                );
                return;
            },
        };

        Surface.signals.@"clipboard-read".impl.emit(
            self,
            null,
            .{},
            null,
        );
    }

    /// The request we send as userdata to the clipboard read.
    const Request = struct {
        /// "Self" is reffed so we can't dispose it until the clipboard
        /// read is complete. Callers must unref when done.
        self: *Surface,
        state: apprt.ClipboardRequest,
    };
};

/// Compute a fraction [0.0, 1.0] from the supplied progress, which is clamped
/// to [0, 100].
fn computeFraction(progress: u8) f64 {
    return @as(f64, @floatFromInt(std.math.clamp(progress, 0, 100))) / 100.0;
}

test "computeFraction" {
    try std.testing.expectEqual(1.0, computeFraction(100));
    try std.testing.expectEqual(1.0, computeFraction(255));
    try std.testing.expectEqual(0.0, computeFraction(0));
    try std.testing.expectEqual(0.5, computeFraction(50));
}
