//! Vendored from InsipidPoint/ghostty-windows (MIT, same license as upstream
//! Ghostty) and adapted for the Ghoztty fork.
//! Win32 application runtime for Ghostty on Windows.
//! Uses native Win32 API for windowing, input, and clipboard.

pub const App = @import("win32/App.zig");
pub const Surface = @import("win32/Surface.zig");

const internal_os = @import("../os/main.zig");
pub const resourcesDir = internal_os.resourcesDir;

test {
    _ = @import("win32/ConfirmDialog.zig");
    // The startup-failure reporter (T1177). Its message composition is the
    // only part of that path a lane can check — the dialog itself needs a
    // desktop — and the whole point of the module is that it speaks when
    // nothing else can, so an untested message is how "loud" becomes "loud and
    // wrong". Listed here because THIS LIST is what pulls a file's tests into
    // the lane: the module was already imported by `App.zig` and compiled, and
    // a deliberately broken assertion inside it still went green until the line
    // below existed.
    _ = @import("win32/startup_error.zig");
    // The side-by-side install's launcher logic (T4117): which app-<v>
    // folder to run and the byte-for-byte command line. The launcher exe is
    // its own root and is not reached from here, so this line is the only
    // thing that runs these tests.
    _ = @import("win32/sbs_layout.zig");
    // ...and the update step that installs app-<v> beside the running one and
    // flips current.json (T4118).
    _ = @import("win32/update_sbs.zig");
    // ...and Ghoztty-Setup.exe's side-by-side install and uninstall (T4157).
    // The setup exe is its own root, so this line runs its tests.
    _ = @import("win32/setup_sbs.zig");
    // ...and the in-place migration of an MSI-installed root to that layout
    // (T4164).
    _ = @import("win32/msi_migrate.zig");
    _ = @import("win32/portable_migrate.zig");
    // ...and the rename every one of those uses on a running image (T4166).
    _ = @import("win32/move_image.zig");
    // ...and the retry, and the naming of the holder, when one is refused (T4704).
    _ = @import("win32/held_file.zig");
    // The update-download progress panel (T1195). Its LAYOUT is the part a
    // lane can check - the paint needs a desktop - and a panel whose rows
    // overlap at 1.5x is a panel nobody can read the status line off.
    _ = @import("win32/UpdateProgress.zig");
    _ = @import("win32/RenameDialog.zig");
    _ = @import("win32/MachineChooser.zig");
    _ = @import("win32/DarkMode.zig");
    // The system accent reader (T304). Listed here so the win32 lane actually
    // COMPILES it before T305 has a caller — an OS-touching module with no
    // reference is not checked by any lane, and discovering that in the
    // wiring task is discovering it too late.
    _ = @import("win32/system_colors.zig");
    // T1405: the paint counter the accent-repaint oracle reads. Its
    // arithmetic is unit-tested here; the line it prints is scored on the box
    // by test\win32\chrome-theme.ps1 section G.
    _ = @import("win32/paint_probe.zig");
    // T1744: the tooltip flag values, and an in-process proof that a
    // `TTF_SUBCLASS` tool is actually relayed. The wrong value shipped for a
    // month because every oracle read the registration, never the relay.
    _ = @import("win32/tooltip_flags.zig");
    // T1866: every product tooltip is created through one constructor, and
    // it makes the control UNOWNED (an owned topmost tip lifted a background
    // window over the user's frontmost one, T1842).
    _ = @import("win32/tooltip_window.zig");
    // T3272: the stack/cursor/deactivated-window trace an unexplained
    // activation logs, so a hover focus steal names its caller.
    _ = @import("win32/activation_trace.zig");
    // The split tree's leaf type and the viewer leaf it makes room for
    // (T90c). ViewerPane has no constructor caller until T90d, and the same
    // rule as system_colors applies: a module no lane compiles is a module
    // nobody has checked.
    _ = @import("win32/PaneView.zig");
    _ = @import("win32/ViewerPane.zig");
    // What the live renderer-crash/browser-kill tests did, for a timeout
    // (T3641); its own test is the refusal to terminate a non-WebView2 pid.
    _ = @import("win32/viewer_crash_probe.zig");
    // The composition-hosted viewer host's UI Automation override provider (T4080).
    _ = @import("win32/viewer_uia_host.zig");
    // The desktop snapshot + crop (T647). Its only caller, the feedback
    // composer's region selector, went with the composer (T3962); listed so
    // the module and its tests still compile until a later slice decides
    // whether anything else takes it up.
    _ = @import("win32/screen_capture.zig");
    // The session roster's planes (T1783, split out of SessionRoster.zig),
    // listed for the same reason: the roster imports them, which compiles
    // them and runs none of the tests that moved with them.
    _ = @import("win32/session_roster_input.zig");
    _ = @import("win32/session_roster_rows.zig");
    _ = @import("win32/session_roster_paint.zig");
    _ = @import("win32/confirm_dialog_layout.zig");
    _ = @import("win32/confirm_dialog_window.zig");
    // The shared GDI brush/pen cache the chrome painters use (T2998).
    _ = @import("win32/brush_cache.zig");
    // The one place the viewer runs `git` (T636), and since T818 the one place
    // a wedged git is given up on. Listed in its own right for the reason this
    // list exists: ViewerPane already imported it, so it compiled, and its
    // tests still ran nowhere — and the deadline is a thing that can only be
    // checked by actually spawning a child that does not come back.
    _ = @import("win32/git_run.zig");
    _ = @import("win32/worker_pool.zig");
    // The GDI+ image decoder behind the hero thumbnail and the feedback
    // carousel (T397/T646). Listed here for the reason the whole list exists:
    // it was already imported and compiled, and its tests still ran nowhere —
    // the T669 alpha regression was written, went green against a build that
    // never executed it, and only a `-Dtest-filter` naming the test itself
    // showed the lane had skipped it. Its assertions need real GDI+, so the
    // win32 lane is the only one that can host them.
    _ = @import("win32/gdiplus_decode.zig");
    // The WIC decode behind an image pane's ctrl+C (T1872). Same reason: its
    // assertions need the real codec registry.
    _ = @import("win32/image_copy.zig");
    // The image pane's scratch folders (T3241): the owner lock and the sweep of
    // abandoned folders need a real file system and real sharing modes.
    _ = @import("win32/viewer_scratch.zig");
    // The document read worker (T3224): its queue and generation hand-off run
    // real pooled workers.
    _ = @import("win32/ViewerDocumentRead.zig");
    // The resource request worker (T3245): its FIFO queue, the 3-tier
    // resolution's stat probes and the range reads run real pooled workers
    // against a real file system.
    _ = @import("win32/ViewerResourceServe.zig");
    // The image decode worker (T3043) and the close hand-off all three
    // viewer file workers share (T3311): a pane that closes mid-read lets go
    // of the job instead of joining, and the worker frees it.
    _ = @import("win32/ViewerImageDecode.zig");
    _ = @import("win32/worker_handoff.zig");
    // The COM callback object every WebView2 handler is an instance of
    // (T376). Listed in its own right, not just as webview2.zig's import:
    // its refcount and interface matching are the part a fifth handler would
    // have got wrong, so the lane should name what it is checking.
    _ = @import("win32/com.zig");
    // The WebView2 host floor (T372): the loader-less runtime probe and the
    // shared environment. Same rule again — T373 is its first caller, and a
    // module that touches the registry, LoadLibraryW and a COM vtable is the
    // last one that should go uncompiled until then.
    _ = @import("win32/webview2.zig");
    // The iframe interfaces (T928). ViewerPane imports them, which compiles
    // them and runs none of their slot assertions — the reason this list
    // exists — and a slot in the wrong position calls the wrong method in the
    // browser process.
    _ = @import("win32/webview2_frame_iface.zig");
    // The agent-refresh relaunch guard (T421). Its spec parser is the only
    // thing standing between a malformed environment variable and a guard that
    // waits on the wrong pid, so the lane compiles and checks it in its own
    // right.
    _ = @import("win32/relaunch_guard.zig");
    // The Disconnect policy and its detach pin (T1390). Both are pure, and the
    // pin's whole reason for existing is an ORDERING invariant that a desktop
    // test could only observe by accident — so the lane is where it is checked.
    _ = @import("win32/session_disconnect.zig");
    // The update applier (T1178). Same argument as the guard above: it is the
    // process that replaces the app on disk, it runs when no app is left to
    // notice it going wrong, and its staging paths are per lineage so a debug
    // run cannot install over the user's release.
    _ = @import("win32/update_install.zig");
    // Restart Manager participation (T1204). Listed here for the T1191 reason
    // the startup reporter above is: nothing else pulls this module's tests
    // into the lane, and its whole subject — which restart flags we ask for,
    // and telling an installer's close from a logoff — is decided by constants
    // that a lane can check and a running install cannot be asked to repeat.
    _ = @import("win32/restart_manager.zig");
    // The unanswered-forward takeover (T2892): the line between a refusal and
    // no answer at all is what decides whether a crash relaunch brings a window
    // back or exits behind a dying instance, and nothing else reaches it here.
    _ = @import("win32/orphan_endpoint.zig");
    // The installer prepare step (T1207). Its command-line parser decides
    // whether a normal `ghoztty.exe` start is quietly turned into a
    // non-terminal, and its image list is what stands between an MSI and the
    // user's live sessions — both are constants and pure logic a lane can
    // check, and neither can be asked of a running install.
    _ = @import("win32/install_prepare.zig");
    // The installer maintenance prompt (T1291). Same argument as the prepare
    // step above, plus one of its own: the two exit codes it hands msiexec ARE
    // the feature — 0 repairs, 1602 cancels quietly, and any other value is
    // error 1721 in the user's face — and no lane can learn that from a real
    // install, because a real install would replace the user's Ghoztty.
    _ = @import("win32/install_maintenance.zig");
    _ = @import("win32/install_restart.zig");
    // Escaping the app's job object, and measuring who is in it (T524, T426).
    // Both are what stands between a daemon/supervisor and dying with the
    // process it exists to outlive, so the lane compiles and checks them in
    // their own right rather than only through their callers.
    _ = @import("win32/job_spawn.zig");
    _ = @import("win32/job_object.zig");
    // The startup self-escape from the agent's kill-on-close PTY job (T675).
    // Its decision function is what stands between a pane-launched app and
    // dying mid-refresh — and equally between a clean launch and a pointless
    // re-exec — so the lane checks it in its own right.
    _ = @import("win32/job_escape.zig");
    // The named-target registry (T121). Its auto `window-N` allocator is the
    // thing that must never re-mint a name a restored window already adopted,
    // and that is pure logic worth checking in its own right.
    _ = @import("win32/IpcRegistry.zig");
    // The retried clipboard open (T850). Every clipboard user on Windows
    // shares one machine-wide, serialized resource, and the difference between
    // one attempt and a bounded retry is whether "copy did nothing" is a
    // routine outcome — so the budget is checked in its own right rather than
    // only through whichever caller happens to be compiled.
    _ = @import("win32/clipboard_open.zig");
    // The box-wide lock every clipboard test takes its turn under (T850,
    // shared since T2353). Its exclusion and its dead-holder hand-off are what
    // keep two loop lanes' clipboard tests from reddening each other, so they
    // are checked in their own right.
    _ = @import("win32/clipboard_test_lock.zig");
    // The `ghoztty://` URL scheme's win32 half (T695): the registry entry a
    // clicked link is resolved through, and the activation process that
    // answers it. The registration strings decide whether a link reaches this
    // build at all, so the lane checks them rather than only the grammar.
    _ = @import("win32/url_scheme.zig");
    // The four modules T1191's reachability sweep found with tests that had
    // never once executed. Each is imported and used by `App.zig`,
    // `IpcHandlers.zig` or `Surface.zig` — which is exactly what makes the
    // silence hard to see: they compile in every lane, they read as covered,
    // and the lane skipped all sixteen of their tests. THIS LIST is the only
    // thing that pulls them in, so they are named here and the sweep
    // (`test/win32/test-reach-audit.ps1`) fails if any win32 module with
    // tests drops off the chain again.
    _ = @import("win32/AgentIntegrationsDialog.zig");
    _ = @import("win32/ipc_agent_integration.zig");
    _ = @import("win32/ipc_whats_new.zig");
    _ = @import("win32/ipc_frame_pacing.zig");
    _ = @import("win32/ipc_shortcut_guide.zig");
    _ = @import("win32/ipc_settings.zig");
    _ = @import("win32/ipc_workspaces.zig");
    _ = @import("win32/ipc_restart_pane.zig");
    _ = @import("win32/ipc_report_problem.zig");
    _ = @import("win32/whats_new_notes.zig");
    _ = @import("win32/winrt_comp.zig");
    _ = @import("win32/comp_spike_stats.zig");
    _ = @import("win32/wgc_capture.zig");
    _ = @import("win32/comp_surface.zig");
    _ = @import("win32/chrome_comp.zig");
    // The pane header glyph's mask cache (T4388).
    _ = @import("win32/sidebar_symbol_dc.zig");
    // The tucked strips' blade layers on the compositor (T2796).
    _ = @import("win32/blade_rides.zig");
    _ = @import("win32/child_comp.zig");
    // A tree pane's background floor on a window with no redirection surface (T4436).
    _ = @import("win32/pane_floor.zig");
    _ = @import("win32/desk_edge_backstop.zig");
    // The window's chrome host handed to a single-window adopter (T4607).
    _ = @import("win32/chrome_host_handoff.zig");
    _ = @import("win32/pane_layer_fade.zig");
    _ = @import("win32/handoff_veil.zig");
    _ = @import("win32/switch_timing.zig");
    _ = @import("win32/handoff_profile.zig");
    _ = @import("win32/adopt_redraw.zig");
    // A switch that beats a viewer's web view (T4665): what it waits for, and
    // the seam that makes the race repeatable.
    _ = @import("win32/viewer_reveal_wait.zig");
    _ = @import("win32/viewer_controller_hold.zig");
    _ = @import("win32/tree_shadow_keep.zig");
    _ = @import("win32/provenance.zig");
    _ = @import("win32/restore_retry.zig");
    _ = @import("win32/resolve_defer.zig");
    _ = @import("win32/persistence_notice.zig");
    _ = @import("win32/restore_placeholder.zig");
    _ = @import("win32/restore_pacing.zig");
    _ = @import("win32/restore_pane_verdict.zig");
    _ = @import("win32/startup_window.zig");
    // Low-power rendering (T1951): who can see a window (the coverage maths)
    // and what a session event means for it.
    _ = @import("win32/occlusion.zig");
    _ = @import("win32/remote_session.zig");
    // The monitor asleep hides every window like a lock does (T4240).
    _ = @import("win32/display_state.zig");
    // What a pane keeps across an app-wide config push (T1957).
    _ = @import("win32/surface_sticky.zig");
    // The floating chrome's one reposition path (T1392) and the pixel proof of
    // what its SWP_NOCOPYBITS does (T1348). Five overlays import it, and the
    // unfiltered lane already ran its tests through theirs (T2238 measured it:
    // a planted failure went red before this line existed). The line makes it
    // filterable - `-Dtest-filter=chrome_reposition` matched nothing without
    // it, because a filter drops the calling tests - and stops its coverage
    // hanging on another file's tests.
    _ = @import("win32/chrome_reposition.zig");
    // App.zig's surface window procedure and class registrations (T3462), and
    // with them the T819 class-redraw tests, which moved out of App.zig. Named
    // here so `-Dtest-filter=app_surface_wndproc` reaches them.
    _ = @import("win32/app_surface_wndproc.zig");
    // App.zig's message-only window procedure (T3463). Named here so
    // `-Dtest-filter=app_msg_wndproc` reaches the plane.
    _ = @import("win32/app_msg_wndproc.zig");
    // App.zig's run loop and teardown (T3464). Named here so
    // `-Dtest-filter=app_run` reaches the plane.
    _ = @import("win32/app_run.zig");
    // Keep the nested restore and handoff regressions filterable (T4667).
    _ = @import("win32/app_restore_build.zig");
    _ = @import("win32/app_restore_link.zig");
    _ = @import("win32/app_layout_capture.zig");
    _ = @import("win32/app_layout_sync.zig");
    _ = @import("win32/app_workspace.zig");
    _ = @import("win32/session_link.zig");
    // Window.zig's chrome theme plane (T3465), and with it the T2993
    // chromePaletteFor memo test. Named here so
    // `-Dtest-filter=window_chrome_theme` reaches the plane.
    _ = @import("win32/window_chrome_theme.zig");
    // Window.zig's geometry plane (T3466), and with it the T1419/T1420
    // Activity panel naming tests. `-Dtest-filter=window_geometry`.
    _ = @import("win32/window_geometry.zig");
    // Window.zig's pane sidebar plane (T3467). No test moved with it; named
    // here so `-Dtest-filter=window_pane_sidebar` reaches the plane.
    _ = @import("win32/window_pane_sidebar.zig");
    // Window.zig's tab open plane (T3468), and with it the T1736 relay-name
    // pin test. `-Dtest-filter=window_tab_open`.
    _ = @import("win32/window_tab_open.zig");
    // Window.zig's tab close plane (T3469), and with it the T1530 chord
    // table VK test. `-Dtest-filter=window_tab_close`.
    _ = @import("win32/window_tab_close.zig");
    // Window.zig's drop targets plane (T3470), and with it the T3470 drop
    // geometry test. `-Dtest-filter=window_drop_targets`.
    _ = @import("win32/window_drop_targets.zig");
    // Window.zig's rearrange drag plane (T3471), and with it the T3471
    // published drag-prop names test. `-Dtest-filter=window_rearrange_drag`.
    _ = @import("win32/window_rearrange_drag.zig");
    // Window.zig's drop commit plane (T3472), and with it the T3472 receiver
    // test. `-Dtest-filter=window_drop_commit`.
    _ = @import("win32/window_drop_commit.zig");
    // Window.zig's pane handoff plane (T3473), and with it the T3473
    // timer-set and header-rect test. `-Dtest-filter=window_pane_handoff`.
    _ = @import("win32/window_pane_handoff.zig");
    // Window.zig's hero carousel plane (T3474), and with it the T3474
    // hero-slot and ease test. `-Dtest-filter=window_hero`.
    _ = @import("win32/window_hero.zig");
    // Window.zig's layout plane (T3475), and with it the T3475 desk
    // cost-mean test. `-Dtest-filter=window_layout`.
    _ = @import("win32/window_layout.zig");
    // Window.zig's overlays plane (T3476), and with it the deskGlows and
    // T4026 deferOpeningGlow tests. `-Dtest-filter=window_overlays`.
    _ = @import("win32/window_overlays.zig");
    // Window.zig's strip faces plane (T3477): the faces a folding or
    // unfolding card wears, the moving strip, and the stack-strip handover,
    // and with it the T3477 faceClip test. `-Dtest-filter=window_strip_faces`.
    _ = @import("win32/window_strip_faces.zig");
    // Window.zig's card regions plane (T3478): badges and banners, pane
    // placement, leaf rects, and the card region cut/apply/plan, and with it
    // the T2516 held-move and T2874 region-cut probe tests.
    // `-Dtest-filter=window_card_regions`.
    _ = @import("win32/window_card_regions.zig");
    // Window.zig's stack state plane (T3479): pane batches, viewer sync, the
    // stack grid, rows and persisted state, focus on show, and the stack,
    // resize and present traces, with the T3479 winRect/traceRect test.
    // `-Dtest-filter=window_stack_state`.
    _ = @import("win32/window_stack_state.zig");
    // Window.zig's stack slide plane (T3480): placeGrid, the glide tree and
    // declare paths, the stack slide plan/run/rest/end, the sidebar column
    // declare, drag holds and stackSlideTick, with the T3480 switch test.
    // `-Dtest-filter=window_stack_slide`.
    _ = @import("win32/window_stack_slide.zig");
    // Window.zig's gutters and strips plane (T3481): placeStashed, the divider
    // and gutter paint and vacated clears, the flat gutter bar, the stack strip
    // bands, labels and UIA strips, with the T3481 switch test.
    // `-Dtest-filter=window_gutters_strips`.
    _ = @import("win32/window_gutters_strips.zig");
    // Window.zig's desk paint plane (T3482): paintPaneDesk, the desk and
    // lights sinks, the flat and overlay passes, glass backdrops and
    // bannerGlass, with the T3482 switch test.
    // `-Dtest-filter=window_desk_paint`.
    _ = @import("win32/window_desk_paint.zig");
    // Window.zig's gutter input plane (T3483): divider and grip hit-tests,
    // row and grip drags, divider bands, the sidebar edge and the lit gutter
    // bar, with the T3483 reach test. `-Dtest-filter=window_gutter_input`.
    _ = @import("win32/window_gutter_input.zig");
    // T3484: the divider drag plane (hover, drag, comp drag thread,
    // preplaced drag visuals), with the gutter-edge test.
    // `-Dtest-filter=window_divider_drag`.
    _ = @import("win32/window_divider_drag.zig");
    // T3485: the split actions plane (new/viewer splits, goto/swap/resize/
    // equalize/zoom, stash/restore, viewer binding actions, pane cwd), with
    // the viewer_dispatch_tags test. `-Dtest-filter=window_split_actions`.
    _ = @import("win32/window_split_actions.zig");
    // T3486: the titles plane (tabs new/goto/select/move, color scheme, DPI,
    // activity aggregate, window/tab titles, tab bar visibility), with the
    // T1524 tab-strip test. `-Dtest-filter=window_titles`.
    _ = @import("win32/window_titles.zig");
    // T4433: the pane header planes - its paint (band, content, tabs, info)
    // with the footprint test, and its commands, text, hit-tests, tabs and
    // drop slots with the header-key test.
    // `-Dtest-filter=window_pane_header`.
    _ = @import("win32/window_pane_header.zig");
    _ = @import("win32/window_pane_header_cmds.zig");
    // T3494: the lifecycle plane (init, createTopLevel, the layout/tab
    // uuids, deinit, releaseWindowBound) with the tab-identity test.
    // `-Dtest-filter=window_lifecycle`.
    _ = @import("win32/window_lifecycle.zig");
}
