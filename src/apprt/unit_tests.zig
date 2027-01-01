//! The apprt package's unit-test aggregator (T1331), imported only by the
//! app's test root (`main_ghostty.zig`), never by `apprt.zig` itself.
//!
//! Its list used to be `apprt.zig`'s own `test {}` block, and that made it
//! reachable from almost everything: `os/open.zig` and `build_config.zig`
//! import `apprt.zig`, and a Zig test binary carries the tests of every file
//! in its import graph, so the session agent's test binary compiled and ran
//! this whole list - window chrome, the viewer, the chooser - because it
//! opens a URL. Here, the `none` and `win32` lanes still run every line of it
//! (the pure win32 modules have no OS imports, T59a), and the agent lane runs
//! only what the agent actually reaches.
const apprt = @import("../apprt.zig");

test {
    _ = apprt.Runtime;
    _ = apprt.runtime;
    _ = apprt.action;
    _ = apprt.ipc;
    _ = @import("structs.zig");

    // Pure win32 hero-mode geometry: no OS imports, so its unit tests run
    // in every app-runtime lane (T59a).
    _ = @import("win32/hero_math.zig");

    // Pure win32 hero-mode thumbnail pacing (T1423), same no-OS-imports deal.
    _ = @import("win32/hero_snap_schedule.zig");

    // The pane's OpenGL pixel format (T2981): the request is pure, and the
    // driver read-back skips off Windows.
    _ = @import("win32/gl_pixel_format.zig");
    // ... and the frame-interval recorder that scores it (T1737).
    _ = @import("win32/frame_pacing.zig");

    // Pure win32 hero carousel tile cards (T3279, Mac d40352d30): shadow,
    // backlight, rim and corner pixels, same no-OS-imports deal.
    _ = @import("win32/hero_tile_card.zig");

    // Pure win32 unfocused-split dim logic (T74), same no-OS-imports deal.
    _ = @import("win32/dim_math.zig");

    // The Settings window's surgical config writer (T2583): the pure text
    // editor, and the store whose tests touch only a temp dir.
    _ = @import("win32/ConfigFileText.zig");
    _ = @import("win32/ConfigFileStore.zig");
    // Its write path (T2664): Ghostty's parser checks every new line, and
    // undo refuses a file that changed since.
    _ = @import("win32/ConfigValidator.zig");
    _ = @import("win32/SettingsModel.zig");
    // Its read side (T2584a): the schema catalog, the files Ghostty loads in
    // order, which later file overrides a key, and the All Settings filter.
    _ = @import("win32/SettingsCatalog.zig");
    _ = @import("win32/SettingsSources.zig");
    // Its window shell (T2675): the frame geometry and the one-line field
    // editor the search box and value fields share.
    _ = @import("win32/settings_window_layout.zig");
    _ = @import("win32/settings_line_edit.zig");
    _ = @import("win32/settings_kbfocus.zig");
    // Its curated pages (T2585): the table, and the drift test that fails
    // when a curated key or option leaves the schema.
    _ = @import("win32/settings_pages.zig");
    // Single-window mode's launch latch (T3180): pure, every lane.
    _ = @import("win32/window_mode.zig");
    // ... and its workspace bookkeeping (T3181): who has the shared window.
    _ = @import("win32/workspace_host.zig");
    // T4664: cold Restore All's bounded first-picture/scrollbar hand-off gate.
    _ = @import("win32/restore_handoff_gate_test.zig");
    // ... what a switch costs, step by step and in viewer work (T4635/T4636).
    _ = @import("win32/handoff_profile.zig");
    _ = @import("win32/viewer_warm_park.zig");
    // ... and the shade's crossfade on a switch (T3183).
    _ = @import("win32/desk_fade.zig");
    // A new pane's two-beat arrival: room made, then a 0.32s fade (T4573).
    _ = @import("win32/pane_arrival.zig");
    // Advanced > Config file and the change toast's words (T2676).
    _ = @import("win32/settings_advanced.zig");
    // The light & dark theme catalog behind Appearance > Theme (T2586).
    _ = @import("win32/theme_catalog.zig");
    // Its tile grid: tab, filter, picked-first, show-all, columns (T2682).
    _ = @import("win32/settings_theme_grid.zig");
    _ = @import("win32/settings_live.zig");
    _ = @import("win32/agent_session_count.zig");
    _ = @import("win32/settings_controls.zig");
    // Appearance's live preview: what it draws with (T2683).
    _ = @import("win32/settings_preview.zig");

    // Planted one-frame defects for the T2373 lab's positive controls
    // (T2383): the spec parser and the fire rule, same no-OS-imports deal.
    _ = @import("win32/lab_plant.zig");

    // Pure win32 pane-popup clipping (T2227), same no-OS-imports deal.
    _ = @import("win32/pane_clip_math.zig");

    // Pure win32 bell title glyph and sound commands (T1890), same deal.
    _ = @import("win32/bell_math.zig");
    _ = @import("win32/pane_hue.zig");

    // Pure win32 needs_input attention rule (T2907), same deal.
    _ = @import("win32/activity_attention.zig");

    // Pure win32 alpha-correct chrome rule for per-pixel-alpha windows
    // (T1787), same no-OS-imports deal.
    _ = @import("win32/chrome_alpha.zig");

    // Pure win32 background-opacity mode rule (T1789): config plus the
    // user's toggle, re-applied on reload. Same no-OS-imports deal.
    _ = @import("win32/opacity_mode.zig");

    // Pure win32 background-blur mechanism choice (T1788): acrylic backdrop,
    // accent fallback below 22H2. Same no-OS-imports deal.
    _ = @import("win32/blur_backdrop.zig");

    // Pure win32 split-tree leaf reference counting (T371): the arithmetic
    // `PaneView` and `Surface` share, including the underflow rule that keeps
    // a pane the tree never accepted from leaking everything underneath. The
    // real leaves need an App, a Window and a child HWND, so this is the only
    // seam their counting can be tested through. Every lane.
    _ = @import("win32/pane_refcount.zig");

    // Pure win32 pane stash model (T1827): invariants of a pane leaving the
    // layout but not the tree. Imports only the shared split tree. Every lane.
    _ = @import("win32/pane_stash.zig");

    // Pure win32 pane tabs model (T4276): several panes sharing one place,
    // one on show. Imports only the shared split tree. Every lane.
    _ = @import("win32/pane_tabs.zig");

    // Pure win32 close undo (T1825): the expiring per-window stack and where
    // a closed pane goes back in its split tree. Imports only the shared split
    // tree. Every lane.
    _ = @import("win32/close_undo.zig");

    // Pure win32 open-dialog registry (T2938): which modal dialogs sit over a
    // window, so `+close` can refuse and `+close --force` can dismiss them.
    _ = @import("win32/open_dialogs.zig");

    // Pure win32 `+rearrange` undo (T2234): which tree an undo puts back, and
    // the by-identity layout a redo rebuilds. Every lane.
    _ = @import("win32/layout_undo.zig");

    // Pure win32 pane sidebar rules (T1828): modes, column widths, the rail
    // monogram, row text, roster order and the panel/rail geometry. Imports
    // only the TOC layout and the shared split tree. Every lane.
    _ = @import("win32/pane_sidebar.zig");

    // Pure win32 pane sidebar tooltips (T1842; the hover-open card went with
    // T2289): the tip text, the toggle's wording and the tile tip's cut.
    // Imports only pane_sidebar.zig. Every lane.
    _ = @import("win32/pane_sidebar_tips.zig");

    // Pure win32 pane sidebar all-windows outline (T1829): the
    // `<project>: <worktree>` split, Finder's name order, the grouping, the
    // outline's line stream and the search terms. Imports only
    // pane_sidebar.zig. Every lane.
    _ = @import("win32/pane_sidebar_outline.zig");

    // Pure win32 pane sidebar defaults file (T1847): the new-window pin and
    // hidden flags and the shared width, parsed and formatted. Imports only
    // pane_sidebar.zig. Every lane.
    _ = @import("win32/pane_sidebar_prefs.zig");
    _ = @import("win32/pane_sidebar_shared.zig");
    _ = @import("win32/pane_sidebar_window_order.zig");
    _ = @import("win32/pane_sidebar_cross_drop.zig");

    // Pure win32 pane sidebar motion (T1843): Mac's busy shimmer and
    // question-ring timing, and when the column needs a clock at all.
    // Imports only std. Every lane.
    _ = @import("win32/pane_sidebar_motion.zig");
    _ = @import("win32/pane_sidebar_rim_cache.zig");
    // When the sidebar's card material reuses its DIB section (T2995).
    _ = @import("win32/pane_sidebar_card_surface.zig");

    // Pure win32 frame-clock subscriptions and interval stats (T2365).
    _ = @import("win32/frame_clock.zig");
    _ = @import("win32/pane_sidebar_order.zig");
    _ = @import("win32/pane_sidebar_reorder.zig");
    _ = @import("win32/pane_sidebar_transition.zig");

    // Pure win32 pane sidebar card layer (T1865/T1887): the glass sheet the
    // rail is drawn as with glass panes, and the per-pixel alpha the retired
    // hover-open card (T2289) was presented with. Imports only
    // banner_card.zig. Every lane.

    // Pure win32 pane sidebar row actions (T1845): what a click, an
    // Alt-click and the right-click menu do, and which rows offer stash
    // beside their hover x (T2280).
    // Imports only pane_sidebar.zig. Every lane.
    _ = @import("win32/pane_sidebar_menu.zig");
    _ = @import("win32/pane_sidebar_add.zig");
    _ = @import("win32/pane_sidebar_scope.zig");
    _ = @import("win32/pane_sidebar_rename.zig");

    // Pure win32 window-title ownership (T2404): a user's title outranks a
    // script's `+rename`.
    _ = @import("win32/window_title_owner.zig");

    // Pure win32 hidden-window title hold (T2912): a covered or minimized
    // window's title lands on show or every 5s. Imports only std. Every lane.
    _ = @import("win32/held_title.zig");
    _ = @import("win32/strip_label.zig");
    // Pure win32 strip-name memo (T2988): a hidden pane's title change
    // repaints its strip only when the strip would read differently.
    _ = @import("win32/strip_label_memo.zig");

    // Pure win32 hidden-pane poll gate (T2913): a `git-status:` viewer skips
    // its poll while hidden and catches up once on show. Imports only std.
    // Every lane.
    _ = @import("win32/hidden_poll.zig");
    _ = @import("win32/reload_gate.zig");
    // Pure win32 viewer dead-renderer policy (T3107): reload, capped. Imports
    // only std. Every lane.
    _ = @import("win32/viewer_process.zig");
    // Pure win32 hidden-viewer sleep gate (T3035): trim on hide, suspend after
    // a delay, resume before work. Imports only std. Every lane.
    _ = @import("win32/viewer_suspend.zig");

    // Pure win32 pane sidebar search field (T1877): the one-line editing
    // model, Escape's two verbs, and which surfaces filter. Imports only std.
    // Every lane.
    _ = @import("win32/pane_sidebar_search.zig");

    // Pure win32 pane sidebar scrolling (T1878): the viewport, the clamped
    // offset, the sticky project header, revealing a row, the wheel and the
    // overlay thumb. Imports only pane_sidebar.zig. Every lane.
    _ = @import("win32/pane_sidebar_scroll.zig");
    _ = @import("win32/wheel_accum.zig");

    // Pure win32 erase-vs-preserve rule for the resize paint path (T1031),
    // same no-OS-imports deal.
    _ = @import("win32/resize_paint.zig");
    _ = @import("win32/resize_prelayout.zig");
    // What a chrome paint's clip means with no redirection surface (T4426).
    _ = @import("win32/paint_clip.zig");
    // ... and the window DC that gives a chrome paint that clip (T4505); its
    // read-back skips off Windows, as gl_pixel_format's does.
    _ = @import("win32/chrome_dc.zig");
    _ = @import("win32/resize_burst.zig");
    _ = @import("win32/size_burst.zig");
    _ = @import("win32/resize_content.zig");

    // Pure win32 background-tint color math (T67), same no-OS-imports deal.
    _ = @import("win32/color_math.zig");

    // (The pure user-PATH logic moved to `os/path_env.zig` with T42 — the
    // agent's user-env overlay needs it too — and is exercised from
    // `os/main.zig`'s test block, i.e. in every lane rather than just this one.)

    // Pure win32 Claude Code setup logic (T71), same no-OS-imports deal.
    _ = @import("win32/claude_setup.zig");
    // Which agents the integration offer names, one answer per agent (T2604).
    _ = @import("win32/agent_offer.zig");
    // Where the claude CLI is found: override, PATH, well-known homes (T1620).
    _ = @import("win32/claude_locate.zig");

    // Pure win32 managed-artifact marker + install-state grammar (T865),
    // same no-OS-imports deal.
    _ = @import("win32/managed_marker.zig");

    // Win32 marker-guarded atomic writer (T865). Plain `std.fs` plus a
    // comptime-guarded Windows rename/reparse probe, so it compiles and its
    // tempdir tests run in every lane on both seats (the Windows-only tests
    // skip themselves elsewhere).
    _ = @import("win32/managed_file.zig");

    // Embedded agent-integration assets (T866): @embedFile only, no OS
    // imports, so the content checks run in every lane on both seats.
    _ = @import("win32/GhosttyAssets.zig");
    // The Windows wording of the ghoztty skill (T1327), same lanes.
    _ = @import("win32/skill_rewrite.zig");

    // Agent-runtime registry enum + hook-script layout (T867), pure logic in
    // every lane; the skill/script installers below are std.fs + the T865
    // writer, so their tempdir tests run everywhere too.
    _ = @import("win32/runtime_agent.zig");
    _ = @import("win32/hook_scripts.zig");
    _ = @import("win32/SkillComponent.zig");
    _ = @import("win32/BannerScriptInstaller.zig");

    // Hook registration (T868): deterministic JSON, the per-runtime hook
    // specs, and the component that lands them — Copilot's dedicated file
    // via the T865 writer, Claude's fragment merged into the shared
    // settings.json. Pure logic + std.fs tempdir tests, every lane.
    _ = @import("win32/stable_json.zig");
    _ = @import("win32/hook_spec.zig");
    _ = @import("win32/ClaudeHookSpec.zig");
    _ = @import("win32/CopilotHookSpec.zig");
    _ = @import("win32/HookComponent.zig");
    _ = @import("win32/ClaudeKeybinding.zig");

    // Pure win32 image-vs-text paste rule for a Claude Code pane (T2721),
    // same no-OS-imports deal.
    _ = @import("win32/claude_image_paste.zig");

    // Pure win32 rule for the text a dropped or pasted file list becomes
    // (T3581), same no-OS-imports deal.
    _ = @import("win32/path_paste.zig");

    // Runtime registry + aggregate install flow (T869): the binary probe,
    // the external-plugin manifest gate, the rollback/refcount integration
    // and the UI-facing service. std.fs tempdir tests, every lane.
    _ = @import("win32/runtime_probe.zig");
    _ = @import("win32/claude_plugin_manifest.zig");
    _ = @import("win32/RuntimeIntegration.zig");
    _ = @import("win32/agent_integration_service.zig");

    // Agent Integrations dialog row derivation (T871): pure presentation
    // logic over the service statuses, no OS imports, every lane.
    _ = @import("win32/agent_integrations_vm.zig");

    // Which Apps & Features rows are dead Ghoztty rows (T2679): pure
    // classification, no OS imports, every lane.
    _ = @import("win32/arp_orphan.zig");
    // The installed WSL distros behind the per-pane shell pickers (T3735):
    // the catalog rules are pure; the registry read is Windows-only.
    _ = @import("win32/wsl_distros.zig");
    // Restart Pane with Shell (T3752): the picker list, the carried folder
    // and the submenu id range. Pure.
    _ = @import("win32/restart_shell.zig");
    // T3753: the new-tab shell menu's row ids and label escaping. Pure.
    _ = @import("win32/shell_menu.zig");

    // Claude plugin → app migration (T870): manifest-driven uninstall via
    // Claude's own CLI (injected), banner-state carry-over, stale-script
    // ownership proofs. std.fs tempdir tests, every lane.
    _ = @import("win32/claude_plugin_migration.zig");

    // Pure win32 tab accent-color logic (T72), same no-OS-imports deal.
    _ = @import("win32/tab_color.zig");

    // Pure win32 title-font face resolution (T78), same no-OS-imports deal.
    _ = @import("win32/title_font.zig");

    // Pure win32 leading-spinner-cell split (T60), same no-OS-imports deal.
    _ = @import("win32/title_spinner.zig");

    // Pure win32 update-check tag scan/compare (T24), same no-OS-imports deal.
    _ = @import("win32/update_check.zig");

    // Pure win32 update-APPLY decisions (T1178): which asset, is it really a
    // package, what msiexec is told, how the applier is told what to do. Every
    // lane, same no-OS-imports deal — the one place where "is this an MSI"
    // and "does this URL belong to this release" are answered.
    _ = @import("win32/update_apply.zig");
    // T3393: does a staged package act on THIS copy (pure decision half).
    _ = @import("win32/update_target.zig");
    // T2197: what Ghoztty-Setup.exe says when Windows Installer refuses.
    _ = @import("win32/setup_result.zig");

    // Pure win32 PERSISTENT update affordance (T1673): the escalation ladder
    // behind the menu-button dot, its geometry, the row's wording, and the
    // durable record that makes an offer — and its age — survive a restart.
    // Every lane, same no-OS-imports deal. The user was eighteen releases
    // behind with the packages already staged because the only affordance was
    // a balloon; every number that decides what the dot says is asserted here.
    _ = @import("win32/update_badge.zig");

    // Pure win32 automatic-install timing (T1934): when a staged update
    // installs itself without a click — at launch, after a few idle minutes,
    // never silently with persistence off — and the per-version attempt record
    // that keeps a rejected package from looping. Every lane, no OS imports.
    _ = @import("win32/update_auto_apply.zig");

    // Pure win32 "was the last input a person?" classification (T4566): a
    // program's zero-distance keep-awake nudge no longer holds the idle
    // auto-install off forever. Every lane, no OS imports.
    _ = @import("win32/input_clock.zig");

    // Pure win32 update-DOWNLOAD progress model (T1195): byte formatting, the
    // bar's fill, the marquee for an unknown total, and the movement tracker
    // that tells a stalled download from a merely slow one. Every lane, same
    // no-OS-imports deal.
    _ = @import("win32/update_progress.zig");

    // Pure win32 "your terminal was closed and reopened for an update" notice
    // (T1208): the marker the closing process leaves, when it is too old to be
    // about this launch, and what the balloon says. Every lane, same
    // no-OS-imports deal.
    _ = @import("win32/update_reopen.zig");
    _ = @import("win32/update_click.zig");

    // The config re-read when a loaded file changes on disk (T4071): which
    // files a load reads and the content fingerprint that says whether a
    // reload would see anything new. The watcher `Set` (OS imports) is never
    // referenced from a test, so this stays a pure-module import.
    _ = @import("win32/config_watch.zig");

    // Pure win32 "Ghoztty closed unexpectedly" notice (T2862): how a crash's
    // age is worded and what the balloon a crash relaunch shows says.
    _ = @import("win32/crash_reopen.zig");

    // Pure win32 user-invoked restart policy (T1804): what "Restart Ghoztty"
    // and "Restart Ghoztty and Background Sessions" ask before they act, and in
    // which words. Every lane, same no-OS-imports deal.
    _ = @import("win32/app_restart.zig");

    // Pure win32 "is this window running the build that is on disk?" (T1205):
    // the FILETIME conversion and the started-vs-written comparison behind
    // About's stale-build line and its restart offer. Every lane, same
    // no-OS-imports deal.
    _ = @import("win32/image_freshness.zig");

    // Pure win32 About-box link model (T714): the one place this fork's URLs
    // live, and which of them a given build earns — a tip build has no release
    // page, an unstamped build has no commit page. Every lane, same
    // no-OS-imports deal.
    _ = @import("win32/about_links.zig");

    // The About/openUrl recorder seam (T1555): where an opened link WOULD have
    // gone, for scripts that must not launch a browser. Pure std, every lane.
    _ = @import("win32/open_url_seam.zig");

    // Pure win32 About-box row model (T1556): Version / Build / Commit and the
    // Windows provenance as labelled rows, "Tip Release" for a branch build.
    // Every lane, same no-OS-imports deal.
    _ = @import("win32/about_rows.zig");

    // Pure win32 window-placement memory parse/format/clamp (T85), same
    // no-OS-imports deal.
    _ = @import("win32/window_memory.zig");

    // Pure win32 bundled release-notes parse + the new-since-your-last-
    // version split behind the What's New window (T624), same no-OS-imports
    // deal.
    _ = @import("win32/release_notes.zig");

    // The embedded bundle itself: the Windows notes overlay the shared
    // (Mac) ones per version (T3171).
    _ = @import("win32/release_notes_bundle.zig");

    // Pure win32 last-seen-version tracking — the snapshot-once-at-launch
    // anchor the What's New split reads (T624), same no-OS-imports deal.
    _ = @import("win32/whats_new_seen.zig");

    // Pure win32 What's New window geometry (T624), same no-OS-imports deal.
    _ = @import("win32/whats_new_layout.zig");
    _ = @import("win32/shortcut_catalog.zig");
    _ = @import("win32/shortcut_guide_layout.zig");

    // Pure win32 banner-markdown parser (T35), same no-OS-imports deal.
    _ = @import("win32/banner_markdown.zig");

    // Pure win32 banner strip-inset clamp (T101), same no-OS-imports deal.
    _ = @import("win32/banner_layout.zig");
    _ = @import("win32/banner_glide.zig");
    _ = @import("win32/banner_card_layers.zig");
    _ = @import("win32/pane_sidebar_sheen_layers.zig");
    _ = @import("win32/pane_sidebar_reorder_comp.zig");
    // The sidebar list transitions' compositor layers (T2802).
    _ = @import("win32/pane_sidebar_transition_comp.zig");

    // Pure win32 banner glass-card pixel math (T131), same no-OS-imports
    // deal.
    _ = @import("win32/banner_card.zig");

    // Pure win32 banner-link click scheme + action menu model (T165), same
    // no-OS-imports deal.
    _ = @import("win32/banner_link.zig");
    _ = @import("win32/terminal_link_target.zig");

    // Pure win32 read-only pane badge geometry + contrast floors (T445),
    // same no-OS-imports deal.
    _ = @import("win32/readonly_badge.zig");

    // Pure win32 fullscreen way-out: reveal decision, entry notice, exit
    // button chip (T2011), same no-OS-imports deal.
    _ = @import("win32/fullscreen_exit.zig");

    // Pure win32 key-state model — the key-table stack and the pending key
    // sequence behind the indicator pill (T446), same no-OS-imports deal.
    _ = @import("win32/key_state.zig");

    // Pure win32 key-state pill geometry, contrast floors and card pixels
    // (T446), same no-OS-imports deal.
    _ = @import("win32/key_state_pill.zig");

    // Pure win32 split-divider geometry (T155), same no-OS-imports deal.
    _ = @import("win32/split_geometry.zig");

    // Pure win32 elevated-pane geometry, desk gradient and card raster
    // (T1831), same no-OS-imports deal.
    _ = @import("win32/pane_elevation.zig");
    // The glass sheet rendered across a worker pool (T2702): std threads
    // only, same pixels as pane_elevation's.
    _ = @import("win32/sheet_workers.zig");
    // The stacked-panes layout - minimums, runs, strips, grips (T2082), a
    // port of Mac's PaneLayout - same deal.
    _ = @import("win32/pane_stack_layout.zig");
    // A collapsed row's hull and its mid-row blades (T4575, Mac 9bc4487641
    // PaneLayout.Pin) - same deal.
    _ = @import("win32/pane_stack_pin.zig");
    _ = @import("win32/pane_stack_pieces.zig");
    _ = @import("win32/pane_stack_dragged.zig");
    _ = @import("win32/pane_stack_sweep.zig");
    _ = @import("win32/pane_stack_room.zig");
    _ = @import("win32/pane_stack_shares.zig");
    // What decides which panes of a stacked row are on show - focus
    // history, a row's collapse and slot sizes (T2100), a port of Mac's
    // PaneStackState - same deal.
    _ = @import("win32/pane_stack_state.zig");
    // The window's side of that layout - its split tree as the engine's
    // nodes, the engine's DIPs as pixel rects (T2107) - same deal.
    _ = @import("win32/pane_stack_grid.zig");
    // One grid per chrome paint, lent to every reader (T2994) - same deal.
    _ = @import("win32/paint_memo.zig");
    // The exact ratios behind the tree's f16 ones (T2485 D19) - same deal.
    _ = @import("win32/split_ratio_shadow.zig");
    // What a tucked pane's strip looks like (T2109) - same deal.
    _ = @import("win32/pane_stack_strip.zig");
    // What a screen reader is told about a tucked strip (T2122) - same deal.
    _ = @import("win32/strip_uia.zig");
    // The accent bar a hovered or dragged gutter shows (T2253) - same deal.
    _ = @import("win32/gutter_bar.zig");
    // Where a visual goes in the pane layer, the drag bar on top (T4510) - same deal.
    _ = @import("win32/pane_layer_z.zig");
    // The desk laid opaque under the dragged bar (T4438) - same deal.
    _ = @import("win32/drag_bar_backing.zig");
    // How a card glides when a stack's run changes (T2102) - same deal.
    _ = @import("win32/pane_stack_slide.zig");
    // Which glide ticks can skip the live layout pass (T2828) - same deal.
    _ = @import("win32/glide_landing_timer.zig");
    _ = @import("win32/pane_move_trace.zig");
    // Terminals hold their size under a drag, one resize per settle (T2459).
    _ = @import("win32/drag_hold.zig");
    // The header bands a flat window painted, for the next layout to clear (T4295).
    _ = @import("win32/vacated_headers.zig");
    // The strip face a card fades to as it narrows into its strip (T2288).
    _ = @import("win32/strip_face.zig");
    _ = @import("win32/backdrop_pool.zig");
    // The shadow each strip casts on the next one out (T2307).
    _ = @import("win32/blade_shadow.zig");
    // One card's drop shadow as its own premultiplied layer, for the
    // compositor to move with the card (T2740).
    _ = @import("win32/shadow_layer.zig");
    // A stack strip's blade shadow as its own layer, kept off the bands in
    // front of it (T2743).
    _ = @import("win32/blade_layer.zig");
    // A divider or stack-grip drag that folds panes into strips and back
    // (T2124, Mac's RowDrag) - same deal.
    _ = @import("win32/stack_drag.zig");
    // Random split, close, stash, focus, drag and undo sequences over all of
    // the above, the rules a strip lives by checked after every step (T2129,
    // Mac's PaneStackFuzzTests) - same deal.
    _ = @import("win32/pane_stack_fuzz.zig");
    // Mid-row blades saved with the window and taken back (T4578, Mac
    // midRowBladesRoundTripAdditively) - same deal.
    _ = @import("win32/pane_stack_persist_tests.zig");
    // A pane's own progress light - the ring circling a busy pane and the
    // percentage line across its top (T1899) - same deal.
    _ = @import("win32/busy_light.zig");
    // The desk's palettes - the ocean and a window's own seeded gradient
    // (T1832) - same deal.
    _ = @import("win32/desk_palette.zig");
    // Which modified keys ride past ConPTY as the kitty / modifyOtherKeys
    // bytes the program asked for (T2693), same deal.
    _ = @import("win32/kitty_key_bridge.zig");
    // The glass title bar's desk band and its contrast scrim (T1886), same
    // deal.
    _ = @import("win32/chrome_glass.zig");

    // Pure win32 rearrange-mode drop resolution — which of the five drops a
    // drag point means, across a SET of candidate windows (T1528), same
    // no-OS-imports deal.
    _ = @import("win32/pane_drop.zig");
    _ = @import("win32/pane_gap.zig"); // T2704: divider drops
    _ = @import("win32/pane_layout.zig"); // T2705: a drop that leaves the pane in place

    // Pure win32 rearrange-mode drop PREVIEW geometry — the rect a resolved
    // drop would put the dragged pane in (T1531), same no-OS-imports deal.
    _ = @import("win32/drop_highlight.zig");
    _ = @import("win32/pane_drag_ghost.zig"); // T2703

    // Pure win32 rearrange-mode pane-header geometry — the band a pane grows
    // while the mode is on, and what a point in it means (T1530), same
    // no-OS-imports deal.
    _ = @import("win32/rearrange_header.zig");

    // Pure win32 pane header tab strip (T4304, Mac PaneHeaderTabLayout):
    // content-wide tabs capped at 200pt, shrinking in proportion, and what a
    // point on the strip means.
    _ = @import("win32/pane_header_tabs.zig");
    _ = @import("win32/header_drop_slot.zig");

    // Pure win32 pane header ... menu (T4280, Mac PaneHeaderCommands.menu):
    // its rows, their order, enablement and the action each advertises.
    _ = @import("win32/pane_header_menu.zig");
    _ = @import("win32/pane_minimize.zig");

    // Pure win32 hover grab handle - the band that reveals it, its two
    // states, and its pixels (T1830), same no-OS-imports deal.
    _ = @import("win32/pane_grab_handle.zig");

    // Pure win32 cross-window pane relocation rules — what the window a pane
    // LEAVES has to do, and where a popped-out window lands (T1538), same
    // no-OS-imports deal.
    _ = @import("win32/pane_relocate.zig");

    // Pure win32 choice of where a new tab/split's cwd comes from: the parent
    // shell's own directory for a local agent pane, the agent's GET_CWD only
    // when nothing is known here or the pane is on another machine (T3135).
    _ = @import("win32/inherit_cwd.zig");

    // Pure win32 split-divider drag SEMANTICS — which other boundaries hold
    // their pixel when one divider moves (T533), same no-OS-imports deal.
    _ = @import("win32/split_resize.zig");

    // Pure win32 tab-strip geometry (T202), same no-OS-imports deal.
    _ = @import("win32/tab_strip_layout.zig");

    // Pure win32 per-tab title-width cache — which strip paints re-measure a
    // title (T3117), same no-OS-imports deal.
    _ = @import("win32/tab_title_width.zig");

    // Pure win32 tab-tooltip text derivation — home→~ and middle-component
    // elision (T447), same no-OS-imports deal.
    _ = @import("win32/tab_tooltip.zig");

    // Pure win32 command-palette jump-entry derivation — title fallback,
    // subtitle suppression, filter matching (T555), same no-OS-imports deal.
    _ = @import("win32/palette_jump.zig");

    // Pure win32 command-palette ordering and recent-command history —
    // alphabetical order and the "Recent" section (T891), same
    // no-OS-imports deal.
    _ = @import("win32/palette_order.zig");

    // Pure win32 icon-button geometry shared by the tab strip and the pane
    // banner (T204), same no-OS-imports deal.
    _ = @import("win32/icon_button.zig");
    _ = @import("win32/chrome_button.zig");
    _ = @import("win32/text_button.zig");

    // Pure win32 pane-sidebar symbols, Mac's drawn icon set (T2357), same
    // no-OS-imports deal.
    _ = @import("win32/sidebar_symbol.zig");
    // T2358: the empty stash tray's dashed, antialiased well.
    _ = @import("win32/dashed_well.zig");

    // Pure win32 caption-bar geometry (T254), same no-OS-imports deal.
    _ = @import("win32/caption_layout.zig");

    // Pure win32 per-pixel tab silhouette + rim (T206), same no-OS-imports
    // deal.
    _ = @import("win32/tab_shape.zig");

    // Pure win32 chrome color resolution — system accent + the derived
    // bar/hover/text palette (T304), same no-OS-imports deal.
    _ = @import("win32/chrome_theme.zig");

    // Pure win32 dialog type ramp — caption/body/subtitle in one place
    // (T310), same no-OS-imports deal.
    _ = @import("win32/type_ramp.zig");

    // Pure win32 PANEL color resolution — the Activity Monitor / chooser /
    // carousel surfaces, wells, marks and their floors (T308), same
    // no-OS-imports deal.
    _ = @import("win32/panel_theme.zig");

    // Pure win32 viewer JS bridge — the injected shim/selection blob and the
    // messages that come back up it (T375), same no-OS-imports deal.
    _ = @import("win32/viewer_bridge.zig");

    // Pure win32 layered-overlay z-order policy (T142), same
    // no-OS-imports deal.
    _ = @import("win32/overlay_zorder.zig");

    // Pure win32 WebView2 path/version math — the arithmetic half of the
    // loader-less runtime probe (T372), same no-OS-imports deal.
    _ = @import("win32/webview2_paths.zig");

    // Pure win32 viewer error-card geometry (T373), same no-OS-imports deal.
    _ = @import("win32/viewer_error_card.zig");

    // Pure win32 file-viewer content logic — mode by extension, the 3-tier
    // resource resolver's path math, and the `window.__viewer` calls (T90e),
    // same no-OS-imports deal.
    _ = @import("win32/viewer_content.zig");

    // The GTK viewer's two WebKit custom schemes - origins, the template and
    // page grants, the page URL (T3410). Pure, no GTK imports, so every lane
    // runs it, like the win32 modules above.
    _ = @import("gtk/viewer_scheme.zig");
    _ = @import("gtk/viewer_glass_scheme.zig");

    // WSLg's GPU default for the GTK app's renderer - when to set
    // GALLIUM_DRIVER=d3d12 and when the user's choice stands (T3350). Pure,
    // no GTK imports.
    _ = @import("gtk/wslg_gpu.zig");
    _ = @import("gtk/wslg_display.zig");
    // ...and its renderer: the old gl one, whose window close does not
    // crash Mesa d3d12 (T3796).
    _ = @import("gtk/wslg_renderer.zig");

    // The GTK viewer nav chrome's pure half - the template URL that carries
    // its file through history, and a GDK key event onto the shared chord
    // tables (T3412). No GTK imports, like viewer_scheme.zig.
    _ = @import("gtk/viewer_chrome.zig");

    // The GTK viewer's reload policy - which file-monitor events are a save,
    // a WebKit termination onto win32's restart budget, the crash card
    // (T3413). No GTK imports, like viewer_chrome.zig.
    _ = @import("gtk/viewer_reload.zig");

    // The GTK viewer's link plane - our scheme origins in win32's spelling,
    // which navigation is a click, popups, the link menu's rows (T3415). No
    // GTK imports, like viewer_chrome.zig.
    _ = @import("gtk/viewer_links.zig");
    // ... and which frame a page message came from: the default-world shim,
    // the private-world relay, and the subframe's linkMenu-only rule (T3554).
    // No GTK imports.
    _ = @import("gtk/viewer_frames.zig");

    // The GTK `ghoztty://` front door's pure half - which argv is the link,
    // what a focus reply means (T3343). No GTK imports.
    _ = @import("gtk/url_activation.zig");
    // ... and what an AppImage launch's AppRun changed, given back to a
    // pane's shell and the agent (T3658). No GTK imports.
    _ = @import("gtk/appimage_env.zig");
    // ... and where such a launch runs the session agent from, so it outlives
    // the image's mount (T3799). No GTK imports.
    _ = @import("gtk/appimage_agent.zig");
    // ... and the /tmp WebKit helper link it re-checks before every web
    // view, so a link another user planted is never used (T3800). No GTK
    // imports.
    _ = @import("gtk/appimage_webkit.zig");

    // The GTK pane banner's pure half - banner markdown to Pango markup, the
    // heading sizes, a cell's alignment, a link's local path (T3339). No GTK
    // imports.
    _ = @import("gtk/banner_markup.zig");
    // ... when the card collapses and to what, and the banner editor's keys
    // (T3559). No GTK imports.
    _ = @import("gtk/pane_banner_rules.zig");
    // ... and the activity state a window shows: the title suffix, the most
    // urgent pane, its tabs' marks (T3561). No GTK imports.
    _ = @import("gtk/window_activity.zig");
    // ... and whether a window or pane can be seen, and when a hidden
    // window's title lands (T3571). No GTK imports.
    _ = @import("gtk/window_seen.zig");
    // ... and what a pane's draws and resizes cost, for the resize
    // measurement (T3792). No GTK imports.
    _ = @import("gtk/draw_stats.zig");
    // ... and the pane sidebar's: a row's text, the mode, where the shared
    // flags are kept (T3557). No GTK imports.
    _ = @import("gtk/pane_sidebar_rows.zig");
    _ = @import("gtk/pane_sidebar_all.zig");
    // ... and what New Window from a remote window says when that machine
    // does not answer (T3827). No GTK imports.
    _ = @import("gtk/remote_open_notice.zig");

    // The GTK image pane's pure half - the picture's sentinel URL, which
    // decoder a format goes to, the Linux missing-codec card, and the Mac's
    // keep-the-zoom-on-a-same-size-reload rule (T3416). No GTK imports.
    _ = @import("gtk/viewer_image.zig");
    // The GTK diff pane's pure half: the panel header, a row's count column
    // and status tint, and the UTF-8 repair a Latin-1 patch needs before
    // WebKit will take it (T3417). No GTK imports.
    _ = @import("gtk/viewer_diff_text.zig");
    // The GTK contents card's pure half: gutter vs overlay for a pane width,
    // the button and the row click, the drag clamp, heading depths (T3418).
    // No GTK imports.
    _ = @import("gtk/viewer_toc.zig");
    // The GTK viewer's worktree provenance for the feedback button: POSIX
    // paths for leg 1 and the /proc listener lookup that is Linux's lsof
    // (T3419). No GTK imports.
    _ = @import("gtk/viewer_worktree.zig");
    // The GTK feedback composer's pure half: the `chrome.webview` shim over
    // WebKit's message handlers, the send/close verbs, and the report's
    // kind/viewport/footer strings (T3544). No GTK imports.
    _ = @import("gtk/viewer_feedback_host.zig");
    // ... and its colours for a light or dark libadwaita style: win32's
    // chrome_theme derivations over the card and accent (T3552). No GTK
    // imports.
    _ = @import("gtk/composer_palette.zig");
    // ... and quoting a page selection into it: the splice at the caret, the
    // quote spans across the page boundary (UTF-16 units, ids), the report's
    // quotes, and the toolbar's Copy message (T3545). No GTK imports.
    _ = @import("gtk/viewer_quote.zig");
    // ... and pictures in it: the `[Image #N]` chip spliced at the caret, the
    // chips seeded down as nodes, the report's images and body links, and the
    // thumbnail/capture sizes (T3546). No GTK imports.
    _ = @import("gtk/viewer_shot.zig");
    // ... and the headless harness's `capture-pane` seam: win32's argument
    // parse plus `--window`, the render size, the reply (T3359). No GTK.
    _ = @import("gtk/capture_seam.zig");
    // The agent's Linux login entry: the systemd user unit and the XDG
    // autostart entry it falls back to, their quoting, names and gates
    // (T3398). No GTK imports.
    _ = @import("gtk/agent_autostart.zig");
    // What a pane drop does to a tab's split tree - split, swap, top-level
    // and divider inserts, and the in-place drop that does nothing (T3564).
    // No GTK imports.
    _ = @import("gtk/pane_drop_apply.zig");
    // Undoing a pane move: every tree it touched rebuilt together, by pane
    // identity (T3706). No GTK imports.
    _ = @import("gtk/move_undo_rules.zig");
    // The card a pane drag carries: its size, hot spot and colours (T3617).
    // No GTK imports.
    _ = @import("gtk/pane_ghost_rules.zig");
    // How a pane drag's live drop preview is painted and placed: the fill
    // and its seam, the swap box and glyph (T3708). No GTK imports.
    _ = @import("gtk/pane_drop_preview.zig");
    // The pane style: which windows get their own gradient desk, which card
    // is lit, the desk texture's size and pixels (T3566). No GTK imports.
    _ = @import("gtk/pane_style.zig");
    // A sidebar row's hover tint: which row tints its pane, the colours, the
    // eased fade (T3823). No GTK imports.
    _ = @import("gtk/pane_hover_tint.zig");
    // Which sidebar rows sheen as busy: a pane working (activity state or a
    // live OSC 9;4 report), a window's roll-up, a header only while folded
    // (T3824). No GTK imports.
    _ = @import("gtk/pane_busy.zig");
    // Stacked panes on GTK: where the grid and cards sit in the stage, a
    // strip's face and its turned label (T3567). No GTK imports.
    _ = @import("gtk/pane_stage_rules.zig");
    // The stage's gutter bar and a gutter's double-click: which gutter a
    // drag's bar sits on, one bar at a time, a double press (T3626). No GTK
    // imports.
    _ = @import("gtk/gutter_bar_rules.zig");
    // The command palette's "… with Shell" rows: the four targets, their
    // prompts, and the Settings > Shell list a pick is made from (T3737).
    // No GTK imports.
    _ = @import("gtk/shell_pick.zig");
    // What a launch does when another build serves the socket: the dialog's
    // buttons, the scripted answer, the window a join forwards (T3598). No
    // GTK imports.
    _ = @import("gtk/launch_handoff_rules.zig");
    // The GTK local-agent upgrade's pure half: what the app does with each
    // agent_upgrade decision, the is-it-the-agent gate before a signal, the
    // skew dialog's buttons and scripted answer (T3600). No GTK imports.
    _ = @import("gtk/agent_upgrade_rules.zig");
    // Cross-machine windows on GTK: a remote machine's name in `+list`, its
    // link state, and the machine copy a re-dial works from (T3597). No GTK
    // imports.
    _ = @import("gtk/RemoteLink.zig");
    // ... and the POSIX half of win32's git runner it spawns git through:
    // the deadline and the cancel end the whole process group (T3417).
    // Off Windows only, whose win32 lane covers the job object - importing it
    // there would pull git_run's Windows tests into this lane as well.
    if (comptime @import("builtin").os.tag != .windows) _ = @import("gtk/git_run_posix_test.zig");

    // Pure win32 image-viewer zoom rules — what 100% means, best-fit's refusal
    // to upscale, the double-click toggle and the step/clamp (T1183), same
    // no-OS-imports deal.
    _ = @import("win32/viewer_image.zig");

    // Pure win32 viewer document read - the BOM drop, the not-text and
    // too-large cards, and the script build that now runs on a worker
    // (T3224), same no-OS-imports deal.
    _ = @import("win32/viewer_document.zig");

    // The viewer slow-path test seam's parsing (T3245), same no-OS-imports
    // deal.
    _ = @import("win32/viewer_slow_path.zig");

    // Pure win32 viewer-on-glass rules — which pages go see-through over a
    // glass pane, and whose light/dark the page then follows (T1885), same
    // no-OS-imports deal.
    _ = @import("win32/viewer_glass.zig");

    // Pure win32 viewer byte-range rules — which slice of a page resource a
    // `Range` header asks for, and the headers that describe it, so a video
    // in a rendered page can seek (T1580), same no-OS-imports deal.
    _ = @import("win32/viewer_range.zig");

    // Pure win32 viewer history rules - which local page Back may return to,
    // and with what read access (T4674), same no-OS-imports deal.
    _ = @import("win32/viewer_html_history.zig");

    // Pure win32 git-diff viewer logic — the `git-status:`/`git-diff:` spec,
    // the git invocations it shapes, the `-z` output parsing and the
    // `window.__viewer` diff calls (T463), same no-OS-imports deal.
    _ = @import("win32/viewer_diff.zig");

    // Pure win32 viewer address-bar logic — Windows-shaped file-path
    // classification, omnibox completion, display text (T159), same
    // no-OS-imports deal.
    _ = @import("win32/viewer_nav.zig");

    // Pure win32 viewer nav-bar geometry + reveal policy (T159), same
    // no-OS-imports deal.
    _ = @import("win32/viewer_nav_layout.zig");

    // Pure win32 nav-bar idle address field: the cache's width and the two
    // blits that paint the field from it at any width (T2538), same deal.
    _ = @import("win32/viewer_nav_field.zig");

    // Pure win32 find-in-page — how the count reads, the Escape/Return
    // precedence across the pane's text fields, the JavaScript the card
    // evaluates, and the card's geometry (T1184), same no-OS-imports deal.
    _ = @import("win32/viewer_find.zig");

    // Pure win32 viewer worktree provenance — strategy D's classification and
    // the 15s resolution cache (T633), same no-OS-imports deal.
    _ = @import("win32/viewer_worktree.zig");

    // Pure win32 viewer popup routing — which `window.open()` requests leave
    // for the default browser and which become ghoztty windows, plus the size
    // the opener asked for (T163), same no-OS-imports deal.
    _ = @import("win32/viewer_popup.zig");

    // Pure win32 viewer feedback-composer DOCUMENT — where a quoted passage
    // is inserted and which quotes are still in the report (T641), same
    // no-OS-imports deal.
    _ = @import("win32/viewer_feedback_doc.zig");

    // Pure win32 viewer feedback REPORT — the shared JSON format, the source
    // line resolver, and the staging+rename publish (T636), same
    // no-OS-imports deal.
    _ = @import("win32/viewer_feedback_report.zig");

    // Pure win32 viewer feedback IMAGES — stable chip numbering, which chips
    // are still in the report, and the PNG header read (T637), same
    // no-OS-imports deal.
    _ = @import("win32/viewer_feedback_images.zig");

    // Pure win32 viewer feedback composer PAGE — the contenteditable document
    // the composer's own WebView2 loads and the two-way message protocol it
    // speaks (T934), same no-OS-imports deal.
    _ = @import("win32/viewer_feedback_page.zig");

    // Pure win32 byte-offset ⇄ UTF-16 code-unit conversion — the boundary
    // between the pane's UTF-8 buffer and a `W` edit control's character
    // indices (T648), same no-OS-imports deal.
    _ = @import("win32/utf16_offset.zig");

    // Pure win32 region-selector rect math — a drag pulled in any direction,
    // clipped to the desktop, with a zero-area drag as a cancel (T647), same
    // no-OS-imports deal.
    _ = @import("win32/region_select.zig");

    // Pure win32 PNG encoder — what a clipboard bitmap becomes on its way into
    // a feedback report (T637), same no-OS-imports deal.
    _ = @import("win32/png_encode.zig");

    // Pure win32 pane-content capture — the `capture-pane` request shape, the
    // size a capture is taken at, and the bottom-up-BGRA → top-down-RGB
    // transform between the renderer's readback and the PNG encoder (T275),
    // same no-OS-imports deal.
    _ = @import("win32/pane_capture.zig");

    // Pure win32 hovered-frame capture — the `capture-hover` request shape,
    // the client/non-client routing decision, the 16-bit `lparam` point
    // packing and the top-down-BGRA → RGB transform (T282), same no-OS-imports
    // deal.
    _ = @import("win32/hover_capture.zig");

    // Pure win32 packed-DIB header reader — where a clipboard bitmap's pixels
    // actually start (T637), same no-OS-imports deal.
    _ = @import("win32/dib_packed.zig");

    // Pure win32 image COPY — the CF_DIBV5 block and which "PNG" bytes an image
    // pane's ctrl+C publishes (T1872), same no-OS-imports deal.
    _ = @import("win32/image_clipboard.zig");

    // Pure win32 deferred pane-HWND reap gate — whether a posted reap is still
    // aimed at the dead pane window that posted it (T681), same no-OS-imports
    // deal.
    _ = @import("win32/surface_reap.zig");

    // Pure win32 pane-layer rule — whether a terminal pane window gets a
    // composition surface of its own (T2499), same no-OS-imports deal.
    _ = @import("win32/pane_layer.zig");
    // Pure win32 composition-hosted viewer page rules (T4077).
    _ = @import("win32/viewer_comp.zig");
    // The commit-coherence oracle's ledger (T4074), std only.
    _ = @import("win32/commit_coherence.zig");
    // The grip-drag frame hold's knob (T3973), std only.
    _ = @import("win32/grip_frame_hold.zig");
    _ = @import("win32/grow_commit_probe.zig");
    _ = @import("win32/pane_pool.zig");
    _ = @import("win32/trace_ring.zig");

    // Pure win32 surface-window routing — which of a Surface's three windows a
    // message arrived for, and what a WM_DESTROY on it may clear (T613), same
    // no-OS-imports deal.
    _ = @import("win32/surface_window_role.zig");

    // Pure win32 top-level -> pane forwarding rule — what each pane kind is
    // owed when only the top-level window hears WM_DPICHANGED or
    // WM_SETTINGCHANGE (T1579), same no-OS-imports deal.
    _ = @import("win32/window_broadcast.zig");

    // Pure win32 activation reading — which proxy for "is this window the
    // active one" still carries information off the input desktop (T215),
    // same no-OS-imports deal.
    _ = @import("win32/window_active.zig");

    // Pure win32 viewer TOC-card geometry + policy (T160), same
    // no-OS-imports deal.
    _ = @import("win32/viewer_toc_layout.zig");

    // Pure win32 quick-terminal slide geometry + the packed DWM thumbnail
    // properties (T2766), same no-OS-imports deal.
    _ = @import("win32/quick_terminal_slide.zig");

    // Pure win32 diff-pane file tree — git's flat list of changed paths turned
    // into the side panel's nested rows (T464), same no-OS-imports deal.
    _ = @import("win32/viewer_file_tree.zig");

    // Pure win32 viewer chrome-preference parse/format — the persisted
    // side-panel card width (T160), same no-OS-imports deal.
    _ = @import("win32/viewer_prefs.zig");

    // Pure win32 machine-chooser row model + geometry (T172), same
    // no-OS-imports deal.
    _ = @import("win32/chooser_rows.zig");

    // The machine chooser's WARM DEVICE CACHE (T711) - the blob format, and
    // the account scoping that keeps one account's machines from ever being
    // shown under another's sign-in.
    _ = @import("win32/machine_cache.zig");

    // The record of open relay windows that brings them back at the next
    // launch (T3352, Mac `RemoteSessionManifest`): register / capture /
    // mark-don't-drain restore / the file round trip.
    _ = @import("win32/relay_manifest.zig");

    // The machine chooser's REFRESH POLICY (T711) - when the directory is
    // re-asked, when a quiet failure is allowed to speak, and whether a landed
    // answer is worth redrawing for.
    _ = @import("win32/chooser_refresh.zig");

    // What a SELECTED ROW looks like in any win32 list (T828/T1008) — the
    // neutral washes, the accent indicator and the neutral focus rim, shared by
    // the machine chooser and the Activity Monitor's process table.
    _ = @import("win32/list_selection.zig");

    // Pure win32 machine-chooser master-detail layout (T175), same
    // no-OS-imports deal.
    _ = @import("win32/chooser_layout.zig");

    // Pure win32 machine-chooser session roster — the label ladder, the
    // connectable filter, badges and the card geometry (T318), same
    // no-OS-imports deal.
    _ = @import("win32/chooser_sessions.zig");

    // Pure win32 machine-chooser session-list sort order — the comparator, the
    // id-anchored keyboard cursor and the persisted preference (T602), same
    // no-OS-imports deal.
    _ = @import("win32/chooser_session_sort.zig");

    // Pure win32 long-unattached ("forgotten") session notification policy —
    // eligibility, per-episode suppression, the balloon copy (T534), same
    // no-OS-imports deal.
    _ = @import("win32/orphan_notify.zig");

    // Pure win32 machine-chooser per-session CPU meter — the column's
    // geometry, the bar's fill and tone, the number's spelling, and the bounded
    // store one pushed frame lands in (T462), same no-OS-imports deal.
    _ = @import("win32/chooser_cpu.zig");

    // Pure win32 machine-chooser per-ROW machine load (T1440) — the subline's
    // `CPU 12% · 3.2 GB / 16.0 GB` suffix, which rows get a probe, and the
    // per-machine backoff that survives filter churn. No OS imports.
    _ = @import("win32/chooser_load.zig");

    // Pure win32 machine-chooser hover help — which surface is under the
    // pointer and the sentence each one answers with, Mac's `.help()` text
    // word for word (T1633), same no-OS-imports deal.
    _ = @import("win32/chooser_help.zig");

    // The chooser's contextual Restore caption (T3390): "New Window",
    // "Restore", "Restore (N)", Mac's `primaryButtonTitle`.
    _ = @import("win32/chooser_restore.zig");

    // Pure machine-chooser management menu model (T176) and the words of its
    // Rename / Remove flows, shared by the win32 and GTK choosers (T3814).
    _ = @import("win32/chooser_menu.zig");
    _ = @import("win32/chooser_manage_text.zig");

    // Pure relay-account row words (T141), shared by the win32 and GTK
    // machine choosers since T3575, same no-OS-imports deal.
    _ = @import("win32/relay_account_text.zig");

    // Pure win32 machine-chooser per-machine session counts — what each machine
    // row's count capsule says, keyed by machine and kept across selection
    // changes the way Mac caches a roster per machine (T1745), same
    // no-OS-imports deal.
    _ = @import("win32/chooser_row_counts.zig");

    // Pure win32 machine connection-pool bookkeeping — endpoint keying, the
    // lease refcount and the re-dial policy behind one warm connection per
    // remote machine (T461), same no-OS-imports deal.
    _ = @import("win32/machine_pool.zig");

    // Pure win32 Activity Monitor panel layout (T284), same no-OS-imports
    // deal.
    _ = @import("win32/activity_layout.zig");

    // Pure win32 Activity Monitor trend-chart geometry (T284), same
    // no-OS-imports deal.
    _ = @import("win32/trend_gauge.zig");

    // Pure win32 Activity Monitor sampling gate — whether a poll tick should
    // enumerate at all given what the OS says about the panel's visibility
    // (T290), same no-OS-imports deal.
    _ = @import("win32/sample_gate.zig");

    // Pure win32 Activity Monitor process-row model — filter, sort and cell
    // text (T285), same no-OS-imports deal.
    _ = @import("win32/activity_rows.zig");

    // Pure win32 Activity Monitor pane attribution — which Ghoztty pane a
    // process belongs to, and how a pane is NAMED so the label distinguishes
    // it from its siblings (T709), same no-OS-imports deal.
    _ = @import("win32/activity_panes.zig");

    // Win32 filter-box text search — the ONE case-fold substring test behind
    // the machine chooser's and the Activity Monitor's filters (T288). Pure
    // ASCII fast path plus a comptime-guarded `FindNLSStringEx` fold for
    // anything else (T790/D71), so it compiles and its policy tests run in
    // every lane on both seats (the Windows-only tests skip themselves
    // elsewhere).
    _ = @import("win32/text_search.zig");

    // Pure win32 Activity Monitor process-control model — kill labels and
    // wording, failure text, empty state and selection pruning (T286), same
    // no-OS-imports deal.
    _ = @import("win32/activity_actions.zig");

    // Pure win32 Activity Monitor hover-help text — Mac's `.help()` words for
    // the control bar's badge, count, Show all, Kill and New Process (T1634),
    // same no-OS-imports deal.
    _ = @import("win32/activity_help.zig");

    // Pure win32 Activity Monitor machine-card model — the carousel's ordering,
    // per-card text, status dot and focus arithmetic (T296), same no-OS-imports
    // deal.
    _ = @import("win32/activity_cards.zig");

    // Pure win32 Activity Monitor connection-borrow model — which live window's
    // connection a panel switching machines should borrow instead of dialing a
    // second one (T301), same no-OS-imports deal.
    _ = @import("win32/activity_borrow.zig");

    // Pure win32 Activity Monitor metrics-probe policy — which machines get a
    // probe connection, the refused-dial backoff and the staleness rule that
    // stops a dead link being painted as a live reading (T298), same
    // no-OS-imports deal.
    _ = @import("win32/activity_probe.zig");

    // Pure win32 surface context-menu model (T102), same no-OS-imports deal.
    _ = @import("win32/context_menu.zig");

    // Pure win32 command registry — the one list the palette and the menu
    // system both render (T189), same no-OS-imports deal.
    _ = @import("win32/commands.zig");

    // Pure win32 menu-system tree, mnemonics and per-item state (T143/T189),
    // same no-OS-imports deal.
    _ = @import("win32/menu_bar.zig");

    // Pure win32 menu accelerator labeling — shared by the context menu and
    // the menu system (T190), same no-OS-imports deal.
    _ = @import("win32/menu_label.zig");

    // Pure pane-identity (UUID generation + legacy surface-id target
    // aliases, T113), shared by win32 and GTK (T3361), no OS imports.
    _ = @import("ipc/pane_id.zig");

    // Pure win32 list of panes an IPC verb waits on for their agent session
    // before answering (T1612), same no-OS-imports deal.
    _ = @import("win32/ipc_session_await.zig");

    // When the win32 IPC listener reports a request stuck on the GUI thread,
    // and which stage it is stuck in (T2934), same no-OS-imports deal.
    _ = @import("win32/ipc_stall_report.zig");

    // The overall deadline on a quit-to-install (T4147): budget vs the IPC
    // drain bound and the applier's wait, and the Debug stall seam's parse.
    _ = @import("win32/quit_deadline.zig");

    // A launch blocked by a Ghoztty that does not answer (T4372): the prompt
    // mode, the app-image identity gate on ending it, and the prompt's text.
    _ = @import("win32/hung_owner.zig");

    // The dial behind `+new-remote-window`, carried off the GUI thread
    // (T3022): job lifetime across listener and worker, and the CLI sentences.
    _ = @import("win32/ipc_remote_dial.zig");

    // win32 IPC server per-connection pipe I/O: bounded reads/writes, the
    // bounded hang-up wait and cancel-on-shutdown (T3105). Its tests drive a
    // real named pipe and skip off Windows.
    _ = @import("win32/ipc_pipe_io.zig");

    // Pure win32 session-layout manifest schema + JSON I/O (T89f1), same
    // no-OS-imports deal (LOCALAPPDATA path resolution degrades cleanly off
    // Windows / in the none lane).
    _ = @import("win32/session_layout.zig");

    // The GTK session-layout manifest's pure half on that schema - the
    // file's path, a tree's first leaf, the recorded window size, a viewer
    // leaf's restore (T3551). No GTK imports, so every lane runs what
    // SessionLayout.zig's own tests never could.
    _ = @import("gtk/session_layout_rules.zig");

    // The Linux close's Disconnect offer (T3563): which panes a Disconnect
    // spares, the one machine to name, the widened gate and the detach pin,
    // over win32's pure `session_disconnect` policy. No GTK imports.
    _ = @import("gtk/disconnect_offer.zig");

    // The Linux machine chooser's model (T3674): its rows, detail lines and
    // which sessions it shows in what order, over win32's pure chooser
    // modules. No GTK imports.
    _ = @import("gtk/machine_chooser_rules.zig");

    // Pure win32 refresh policy: whether a tick should re-persist the panes'
    // screens, wait for their output to go quiet, or do nothing at all (T922),
    // same no-OS-imports deal — it is arithmetic over a cursor and a clock.
    _ = @import("win32/layout_refresh.zig");

    // What one of those syncs COST, and whether it crossed the frame budget
    // (T412), same no-OS-imports deal — arithmetic over three durations. The
    // budget it owns is what `test\win32\layout-capture-cost.ps1` asserts
    // against on box.
    _ = @import("win32/layout_cost.zig");

    // The manifest's disk half on its own thread (T3106): latest body wins,
    // a delete never overtaken by an older write, flush-at-quit, and a write
    // that did not land reported so the next capture rewrites. Threads and a
    // fake sink only; no file I/O, no OS imports.
    _ = @import("win32/layout_writer.zig");

    // What one motion tick of a splitter drag costs, and whether that reads as
    // smooth or steppy to the person dragging (T1343), same no-OS-imports deal
    // — arithmetic over a clock and a pane count. The two wait ceilings it
    // owns are the before/after shape `test\win32\drag-perf.ps1` measures on
    // box.
    _ = @import("win32/drag_perf.zig");

    // What DWM did while a stalled glide tick waited (T2952): frames it
    // composed and the longest stretch it went without one, over the targets
    // `stall_probe.zig` reads - arithmetic, no OS imports.
    _ = @import("win32/compose_gap.zig");

    // Which stretch of a glide tick's placement pass waited off the CPU
    // (T2953) - arithmetic over per-phase wall and cycles, no OS imports.
    _ = @import("win32/place_laps.zig");

    // A drag move on the composition tree (T2769): whether its layout pass
    // runs now or coalesces behind the compositor write, and how a pane
    // visual's card shape follows a size its window does not have yet. Same
    // no-OS-imports deal.
    _ = @import("win32/comp_drag.zig");

    // What that same motion tick costs in LAYERED-CHROME operations — the
    // window moves, the `UpdateLayeredWindow` blits and the z-order walks one
    // pane's banner/dim/scrollbar/badge/pill fan out into (T1345). Counting
    // and the two skip policies only; no OS imports.
    _ = @import("win32/chrome_fanout.zig");

    // Pure win32 agent-owned layout blobs — one window in and out of the
    // SET_LAYOUT/GET_LAYOUTS wire shape (T334), same no-OS-imports deal (its
    // only non-std import is `remote/protocol.zig`, which builds in every lane).
    _ = @import("win32/layout_blobs.zig");

    // Its macOS-lineage half (T337): reading a Mac manifest entry as a win32
    // window. `layout_blobs.zig`'s tests already reach it, so the unfiltered
    // lane ran its tests before this line existed (T2041 measured it); the
    // line makes them reachable by `-Dtest-filter=mac_layout_blob` too, and
    // keeps them covered if `layout_blobs.zig`'s tests ever stop calling in.
    _ = @import("win32/mac_layout_blob.zig");

    // Pure win32 cross-machine frame re-anchoring — a window frame authored on
    // another machine's monitors, clamped onto one of ours (T336), same
    // no-OS-imports deal.
    _ = @import("win32/restore_frame.zig");

    // Pure win32 window-placement rules: the workspace/screen coordinate
    // boundary a `WINDOWPLACEMENT` sits on, and which show command a restore
    // asks for (T748). Imports only `restore_frame.zig` for its `Rect`.
    _ = @import("win32/window_placement.zig");

    // Pure utility-window frame memory (T2667): the shortcut guide reopens
    // where the user left it, Mac's frame autosave. Imports restore_frame,
    // window_placement and window_memory.
    _ = @import("win32/panel_frame_memory.zig");

    // Pure win32 background-window z-order rule (T1797): where a window opened
    // without `--focus` sits - behind Ghoztty's frontmost, never over the
    // user's app. No imports.
    _ = @import("win32/background_zorder.zig");

    // Pure win32 local-agent crash-recovery policy: when a dropped shared link
    // is a real drop, and whose session a tree swap may never end (T145). Its
    // only non-std import is the shared-core `remote/connection.zig` link-state
    // enum, which builds in every lane.
    _ = @import("win32/agent_recovery.zig");

    // Pure win32 rule for which IPC requests wait out an in-flight local-agent
    // resolve instead of opening a window without persistence (T1688). Pure
    // std, same no-OS-imports deal.
    _ = @import("win32/resolve_defer.zig");

    // Pure win32 rule for the banner a window carries when it had to open
    // without session persistence because the agent failed to start (T1693).
    // Pure std, same no-OS-imports deal.
    _ = @import("win32/persistence_notice.zig");

    // Pure win32 rule for when the launch's stand-in window may be closed
    // after a late session restore (T1003). Pure std.
    _ = @import("win32/restore_placeholder.zig");

    // Pure win32 rule for the order and pace of a big launch restore (T1163,
    // D102: the last-focused window first, the rest one at a time). Pure std.
    _ = @import("win32/restore_pacing.zig");
    _ = @import("win32/restore_pane_verdict.zig");

    // Pure win32 rule for whether a launch opens its blank startup window now,
    // later, or never (`initial-window`, T2162). Pure std.
    _ = @import("win32/startup_window.zig");

    // Pure win32 non-destructive agent-upgrade policy: is the running agent
    // older than the one we ship, and may it be restarted now or only after a
    // confirmation (T147). Pure std, same no-OS-imports deal.
    _ = @import("win32/agent_upgrade.zig");

    // Pure win32 per-window remote reconnect ladder policy (T365/WP-D1): what
    // counts as a drop, the backoff schedule, when to stop, and the
    // poisoned-session breaker. Same `remote/connection.zig`-only import as
    // `agent_recovery.zig`, so it builds and tests in every lane.
    _ = @import("win32/remote_reconnect.zig");

    // Pure win32 viewer accelerator forwarding: vkey+modifiers → the KeyEvent
    // the app keybind set is consulted with, plus which bound actions a
    // viewer pane forwards at all (T394). Same no-OS-imports deal.
    _ = @import("win32/viewer_accel.zig");

    // Pure win32 window-scoped chords that are NOT binding actions — today
    // just ctrl+shift+n → the machine chooser, defined once so every focus
    // target answers the same keystroke the same way (T746). Same
    // no-OS-imports deal.
    _ = @import("win32/window_chord.zig");

    // Pure win32 rule for who owns the F10 key — the menu bar by default, the
    // user's keybind when they have stated one (T575). Same no-OS-imports deal.
    _ = @import("win32/menu_activation.zig");

    // Pure win32 classification of a failed remote dial — unreachable vs a
    // rejected bearer vs a protocol skew — and the one place each of those
    // three sentences is written (T628). Pure std, no OS imports.
    _ = @import("win32/dial_failure.zig");

    // Pure win32 remote connection pill — the caption-band affordance's
    // wording, geometry and contrast floors (T367). Its only non-std imports
    // are sibling pure modules and the reconnect policy, so it builds and tests
    // in every lane.
    _ = @import("win32/remote_pill.zig");
}
