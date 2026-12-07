//! The win32 command registry (T189): ONE list of every command the app
//! offers a user, with its display name and what it performs.
//!
//! Before this, the command palette owned a private `palette_entries` array
//! inside `Surface.zig`. That is fine while the palette is the only place a
//! command can be reached from — but the menu system (T143) is a second
//! surface over the same commands, and two hand-maintained lists of the same
//! thing drift. That drift is exactly what T57 already cost us once (fork
//! actions existed as keybinds but never made it into the palette's parallel
//! list, so hero mode was undiscoverable even though it worked).
//!
//! So the palette and the menu both read THIS list, and each command is named
//! by a stable `Id` rather than by its index. `menu_bar.zig` references ids;
//! `Surface.zig` renders `registry` in order as the palette. A command that
//! deliberately does not appear in the menu is listed in `menu_bar.omitted`
//! with a reason, and a static test fails if a command is in neither — so
//! adding a command forces a decision instead of silently landing in one
//! surface only.
//!
//! No OS imports, so the unit tests run in every app-runtime lane.

const std = @import("std");
const input = @import("../../input.zig");

/// How a command is performed. Most are a core binding action; a few are
/// apprt-local because there is no binding for them.
pub const Kind = enum {
    /// Perform `Command.action` through `performBindingAction` — the same
    /// path a keybind takes.
    binding,
    /// Open the machine chooser (there is no "new remote window" binding).
    remote,
    /// Open the Activity Monitor panel (T285). Like `remote`, apprt-local:
    /// macOS registers it as a palette-only opener too
    /// (TerminalCommandPalette.swift:179-188).
    activity,
    /// Show the About box (T52).
    about,
    /// Open the "What's New in Ghoztty" window (T624).
    whats_new,
    /// Take the update that is already waiting (T1673) — the action behind
    /// the row the root popup grows while an offer is pending. Deliberately
    /// NOT `check_for_updates`: the check has already happened, possibly days
    /// ago, and re-running it to reach an answer the app is already holding is
    /// a network round trip that can fail in front of somebody who only wanted
    /// to install.
    install_update,
    /// Put the waiting offer away (T1754) — Mac's "Cancel or Skip Update",
    /// which answers Sparkle's offer with `.dismiss`: not now, ask again at the
    /// next scheduled check. It forgets nothing about the release itself.
    dismiss_update,
    /// Install the agent integrations for every detected agent (T870).
    claude,
    /// Report a Problem… (T4113): ask for a note, then send it with the log
    /// tail and any unsent crash reports (`crash_auto_send.reportProblem`).
    report_problem,
    /// Open the documentation in the default browser (macOS "Ghoztty Help").
    help,
    /// Open a file-picker and show the chosen file in a viewer split (T396).
    /// Like `remote`, apprt-local: macOS registers the three viewer entries
    /// as palette-only openers too (TerminalCommandPalette.swift:195-219 →
    /// ViewerCommands.swift).
    viewer_open_file,
    /// Prompt for a web address and open it in a viewer split (T396).
    viewer_open_url,
    /// Open a blank browser viewer split with the caret in its address
    /// field (T396) — the interactive `+split --view=about:blank`.
    viewer_open_browser,
    /// Relaunch the app, leaving the background sessions running (T1804).
    restart_app,
    /// Restart the background agent too, ending its sessions (T1804).
    restart_app_and_agent,
    /// Explain the waiting background-process update and offer to install it
    /// now (T1068). Listed only while one is waiting.
    install_agent_update,
    /// A second step (T3751): the palette swaps its list for the installed
    /// shells (`SettingsWindow.installedShells`), and the pick opens
    /// `Command.shell_target` on that shell, the way `--shell=<spec>` does.
    with_shell,
};

/// Where a "… with Shell" command opens the shell the user picks (T3751).
pub const ShellTarget = enum {
    new_tab,
    new_window,
    split_right,
    split_down,

    /// The search box's cue while the shell list is up: says what the pick
    /// will open, since the list itself is just shell names.
    pub fn prompt(self: ShellTarget) []const u8 {
        return switch (self) {
            .new_tab => "New tab with which shell?",
            .new_window => "New window with which shell?",
            .split_right => "Split right with which shell?",
            .split_down => "Split down with which shell?",
        };
    }
};

/// Stable identity for a command. The name is the identity — reordering
/// `registry` must never change what an id means, because menu items and
/// `TrackPopupMenuEx` command ids are keyed on it.
///
/// Ids are also used AS win32 menu command ids (`@intFromEnum + 1`, so that
/// zero stays "dismissed without choosing"); see `menu_bar.menuCommandId`.
pub const Id = enum {
    new_window,
    new_remote_window,
    activity_monitor,
    new_tab,
    close_surface,
    close_tab,
    close_window,
    close_all_windows,
    previous_tab,
    next_tab,
    last_tab,
    split_right,
    split_down,
    split_left,
    split_up,
    focus_split_right,
    focus_split_down,
    focus_split_left,
    focus_split_up,
    focus_split_previous,
    focus_split_next,
    swap_split_right,
    swap_split_down,
    swap_split_left,
    swap_split_up,
    toggle_split_zoom,
    toggle_hero_mode,
    toggle_rearrange_mode,
    toggle_pane_sidebar,
    stash_pane,
    restore_stashed_pane,
    equalize_splits,
    move_divider_up,
    move_divider_down,
    move_divider_left,
    move_divider_right,
    toggle_fullscreen,
    toggle_maximize,
    reset_window_size,
    toggle_window_decorations,
    toggle_float_on_top,
    toggle_background_opacity,
    toggle_quick_terminal,
    toggle_visibility,
    toggle_readonly,
    toggle_mouse_reporting,
    copy_to_clipboard,
    paste_from_clipboard,
    copy_url_to_clipboard,
    copy_title_to_clipboard,
    prompt_window_title,
    prompt_tab_title,
    prompt_surface_title,
    prompt_surface_banner,
    select_all,
    undo,
    redo,
    command_palette,
    find,
    find_next,
    find_previous,
    hide_find_bar,
    search_selection,
    jump_to_selection,
    increase_font_size,
    decrease_font_size,
    reset_font_size,
    scroll_page_up,
    scroll_page_down,
    scroll_to_top,
    scroll_to_bottom,
    clear_screen,
    reset_terminal,
    open_config,
    reload_config,
    check_for_updates,
    help,
    about,
    whats_new,
    claude_integration,
    quit,
    viewer_open_file,
    viewer_open_url,
    viewer_open_browser,
    // Appended, never inserted: an id's ordinal IS its win32 menu command id
    // (`menuCommandId`), so a new name goes on the end (T1673).
    install_update,
    dismiss_update,
    restart_app,
    restart_app_and_agent,
    install_agent_update,
    show_keyboard_shortcuts,
    new_tab_with_shell,
    new_window_with_shell,
    split_right_with_shell,
    split_down_with_shell,
    report_problem,
};

/// Where "Ghoztty Help" goes. The docs are the same for every platform, so
/// this is the one string both the menu and the palette open.
///
/// It points at THIS fork (T714). Mac moved its Help item and its About
/// buttons off `ghostty.org/docs` in 6ea66423f — the string-rename pass had
/// renamed the user-visible text and left the URLs upstream, so the fork's own
/// Help menu sent people to a different project's documentation. Windows kept
/// that defect for another six weeks. The constant lives in `about_links.zig`
/// with every other destination in this app, so the Help item and the About
/// box's Docs link cannot drift apart.
pub const help_url = @import("about_links.zig").docs_url;

pub const Command = struct {
    id: Id,
    /// Display name in the command palette. The MENU carries its own title
    /// (Mac's wording, plus a `&` mnemonic) — see `menu_bar.zig`. They are
    /// deliberately allowed to differ: "Toggle Read-Only" reads right in a
    /// searchable palette, "Terminal Read-only" reads right as a checkable
    /// menu row, and both are the same command.
    name: []const u8,
    action: input.Binding.Action,
    kind: Kind = .binding,
    /// The Quit command (T89e): its palette name becomes "Quit Ghoztty (keep
    /// sessions)" when session-persistence is on, to signal that quitting
    /// detaches persistent sessions for re-attach rather than ending them.
    quit_keep: bool = false,
    /// When the palette offers this command (T1676). Almost everything is
    /// always there; a command whose target may not exist is listed only
    /// while it does, the way Mac's `updateOptions` returns nothing unless
    /// `updateViewModel.state.isInstallable` (TerminalCommandPalette.swift).
    /// Hidden rather than greyed: a palette is a search box over what you can
    /// do, and a row that matches and cannot run is noise in the results.
    when: Condition = .always,
    /// Drawn set apart from the ordinary rows (T1754): Mac's
    /// `CommandOption.emphasis` — a heavier title and an accent outline — which
    /// its palette gives the one row offering the update.
    emphasis: bool = false,
    /// Extra words the palette search also matches (T1804), for a command
    /// people look for by a word its title does not contain — "relaunch" for
    /// a row titled "Restart". Space-separated; never displayed.
    keywords: []const u8 = "",
    /// What a `.with_shell` command opens on the picked shell (T3751).
    shell_target: ShellTarget = .new_tab,
};

/// Whether the palette's search text `filter` finds `c`: a case-insensitive
/// substring of its name or of its keywords. An empty filter finds everything.
pub fn matches(c: Command, filter: []const u8) bool {
    if (filter.len == 0) return true;
    if (std.ascii.indexOfIgnoreCase(c.name, filter) != null) return true;
    return c.keywords.len != 0 and std.ascii.indexOfIgnoreCase(c.keywords, filter) != null;
}

/// Whether `filter` finds `c` only through its keywords, not its name
/// (T2173) - the palette ranks those rows behind every title match. False
/// for an empty filter, which ranks nothing.
pub fn keywordOnly(c: Command, filter: []const u8) bool {
    if (filter.len == 0) return false;
    return std.ascii.indexOfIgnoreCase(c.name, filter) == null and matches(c, filter);
}

/// Whether `c` belongs to the palette's pinned section (T1754): Mac's
/// `updateOptions`, a section of its own ABOVE "Recent" and "All Commands".
/// Its rows keep registry order, never sort in with the rest and never enter
/// Recent — Mac's update options carry no command identifier, so its history
/// cannot record them either.
pub fn pinned(c: Command) bool {
    return c.when == .update_pending;
}

/// The app state a conditional command depends on (T1676).
pub const Condition = enum {
    always,
    /// Only while an update offer is pending — the same state that puts the
    /// dot on the menu button and the `Install Update <ver>` row on its popup.
    update_pending,
    /// Only while a newer background process is installed and waiting for a
    /// quiet moment (T1068) — the state behind the menu's "Background Update
    /// Ready…" row.
    agent_update_pending,
    /// Only in a window whose panes run on THIS machine (T3751): the shell
    /// list is this machine's shells, which a pane on a remote machine
    /// cannot run.
    local_window,
};

/// What the palette knows about the app when it builds its rows. Kept to
/// plain values so `available` is a pure function the none lane can test.
pub const State = struct {
    update_pending: bool = false,
    agent_update_pending: bool = false,
    local_window: bool = true,
};

/// Whether the palette should list `c` right now.
pub fn available(c: Command, state: State) bool {
    return switch (c.when) {
        .always => true,
        .update_pending => state.update_pending,
        .agent_update_pending => state.agent_update_pending,
        .local_window => state.local_window,
    };
}

/// Every command, in command-palette display order.
///
/// The order here IS the palette's order, so it stays the order the palette
/// shipped with (T57 and its follow-ups): the frequently used window/split
/// commands first, then clipboard/labels, then font/scroll, then config and
/// app-level commands. The menu imposes its own order (Mac's tree) on the
/// same set.
pub const registry = [_]Command{
    .{ .id = .new_window, .name = "New Window", .action = .new_window },
    .{ .id = .new_remote_window, .name = "New Remote Window", .action = .new_window, .kind = .remote },
    // macOS names it "Open Remote Activity Monitor"; on Windows the panel opens
    // on the LOCAL machine (T285) and grows remote sources in T287, so the name
    // does not promise a remote-only surface.
    .{ .id = .activity_monitor, .name = "Open Activity Monitor", .action = .new_window, .kind = .activity },
    // The three viewer entries (T396), names verbatim from Mac
    // (TerminalCommandPalette.swift:195-219): the only interactive way to
    // open a viewer pane, mirroring the CLI `+split --view=…`.
    .{ .id = .viewer_open_file, .name = "Viewer: Open File in Pane…", .action = .new_window, .kind = .viewer_open_file },
    .{ .id = .viewer_open_url, .name = "Viewer: Open URL in Pane…", .action = .new_window, .kind = .viewer_open_url },
    .{ .id = .viewer_open_browser, .name = "Viewer: Open Browser Pane", .action = .new_window, .kind = .viewer_open_browser },
    .{ .id = .new_tab, .name = "New Tab", .action = .new_tab },
    // T3751: the per-pane shell choice. Each opens a second step listing the
    // installed shells; the keywords find them by a shell's name too.
    .{ .id = .new_tab_with_shell, .name = "New Tab with Shell…", .action = .new_window, .kind = .with_shell, .shell_target = .new_tab, .when = .local_window, .keywords = shell_keywords },
    .{ .id = .new_window_with_shell, .name = "New Window with Shell…", .action = .new_window, .kind = .with_shell, .shell_target = .new_window, .when = .local_window, .keywords = shell_keywords },
    .{ .id = .close_surface, .name = "Close Surface", .action = .close_surface },
    .{ .id = .close_tab, .name = "Close Tab", .action = .{ .close_tab = .this } },
    .{ .id = .close_window, .name = "Close Window", .action = .close_window },
    .{ .id = .close_all_windows, .name = "Close All Windows", .action = .close_all_windows },
    .{ .id = .previous_tab, .name = "Previous Tab", .action = .previous_tab },
    .{ .id = .next_tab, .name = "Next Tab", .action = .next_tab },
    .{ .id = .last_tab, .name = "Last Tab", .action = .last_tab },
    .{ .id = .split_right, .name = "Split Right", .action = .{ .new_split = .right } },
    .{ .id = .split_down, .name = "Split Down", .action = .{ .new_split = .down } },
    .{ .id = .split_right_with_shell, .name = "Split Right with Shell…", .action = .new_window, .kind = .with_shell, .shell_target = .split_right, .when = .local_window, .keywords = shell_keywords },
    .{ .id = .split_down_with_shell, .name = "Split Down with Shell…", .action = .new_window, .kind = .with_shell, .shell_target = .split_down, .when = .local_window, .keywords = shell_keywords },
    .{ .id = .split_left, .name = "Split Left", .action = .{ .new_split = .left } },
    .{ .id = .split_up, .name = "Split Up", .action = .{ .new_split = .up } },
    .{ .id = .focus_split_right, .name = "Focus Split Right", .action = .{ .goto_split = .right } },
    .{ .id = .focus_split_down, .name = "Focus Split Down", .action = .{ .goto_split = .down } },
    .{ .id = .focus_split_left, .name = "Focus Split Left", .action = .{ .goto_split = .left } },
    .{ .id = .focus_split_up, .name = "Focus Split Up", .action = .{ .goto_split = .up } },
    .{ .id = .focus_split_previous, .name = "Focus Previous Split", .action = .{ .goto_split = .previous } },
    .{ .id = .focus_split_next, .name = "Focus Next Split", .action = .{ .goto_split = .next } },
    .{ .id = .swap_split_right, .name = "Swap Split Right", .action = .{ .swap_split = .right } },
    .{ .id = .swap_split_down, .name = "Swap Split Down", .action = .{ .swap_split = .down } },
    .{ .id = .swap_split_left, .name = "Swap Split Left", .action = .{ .swap_split = .left } },
    .{ .id = .swap_split_up, .name = "Swap Split Up", .action = .{ .swap_split = .up } },
    .{ .id = .toggle_split_zoom, .name = "Toggle Split Zoom", .action = .toggle_split_zoom },
    .{ .id = .toggle_hero_mode, .name = "Toggle Hero Mode", .action = .toggle_hero_mode },
    .{ .id = .toggle_rearrange_mode, .name = "Toggle Rearrange Mode", .action = .toggle_rearrange_mode },
    // The pane sidebar and its stash (T1848). The core's own palette titles
    // (`src/input/command.zig`), so the registry row replaces the default
    // rather than sitting beside it (`coversDefault`).
    .{ .id = .toggle_pane_sidebar, .name = "Toggle Pane Sidebar", .action = .toggle_pane_sidebar },
    .{ .id = .stash_pane, .name = "Stash Pane", .action = .stash_pane },
    .{ .id = .restore_stashed_pane, .name = "Restore Stashed Pane", .action = .restore_stashed_pane },
    .{ .id = .equalize_splits, .name = "Equalize Splits", .action = .equalize_splits },
    .{ .id = .move_divider_up, .name = "Move Divider Up", .action = .{ .resize_split = .{ .up, DIVIDER_STEP } } },
    .{ .id = .move_divider_down, .name = "Move Divider Down", .action = .{ .resize_split = .{ .down, DIVIDER_STEP } } },
    .{ .id = .move_divider_left, .name = "Move Divider Left", .action = .{ .resize_split = .{ .left, DIVIDER_STEP } } },
    .{ .id = .move_divider_right, .name = "Move Divider Right", .action = .{ .resize_split = .{ .right, DIVIDER_STEP } } },
    .{ .id = .toggle_fullscreen, .name = "Toggle Fullscreen", .action = .toggle_fullscreen },
    .{ .id = .toggle_maximize, .name = "Toggle Maximize", .action = .toggle_maximize },
    .{ .id = .reset_window_size, .name = "Reset Window Size", .action = .reset_window_size },
    .{ .id = .toggle_window_decorations, .name = "Toggle Window Decorations", .action = .toggle_window_decorations },
    // The name is the core's own palette title for this action
    // (`src/input/command.zig`), so the words a user learns from the Mac or
    // GTK palette find it here too.
    .{ .id = .toggle_float_on_top, .name = "Toggle Float on Top", .action = .toggle_window_float_on_top },
    .{ .id = .toggle_background_opacity, .name = "Toggle Background Opacity", .action = .toggle_background_opacity },
    .{ .id = .toggle_quick_terminal, .name = "Toggle Quick Terminal", .action = .toggle_quick_terminal },
    .{ .id = .toggle_visibility, .name = "Show/Hide All Terminals", .action = .toggle_visibility },
    .{ .id = .toggle_readonly, .name = "Toggle Read-Only", .action = .toggle_readonly },
    .{ .id = .toggle_mouse_reporting, .name = "Toggle Mouse Reporting", .action = .toggle_mouse_reporting },
    .{ .id = .copy_to_clipboard, .name = "Copy to Clipboard", .action = .{ .copy_to_clipboard = .mixed } },
    .{ .id = .paste_from_clipboard, .name = "Paste from Clipboard", .action = .paste_from_clipboard },
    .{ .id = .copy_url_to_clipboard, .name = "Copy URL to Clipboard", .action = .copy_url_to_clipboard },
    .{ .id = .copy_title_to_clipboard, .name = "Copy Title to Clipboard", .action = .copy_title_to_clipboard },
    .{ .id = .prompt_window_title, .name = "Change Window Title…", .action = .prompt_window_title },
    .{ .id = .prompt_tab_title, .name = "Change Tab Title…", .action = .prompt_tab_title },
    .{ .id = .prompt_surface_title, .name = "Change Pane Title…", .action = .prompt_surface_title },
    .{ .id = .prompt_surface_banner, .name = "Set Pane Banner…", .action = .prompt_surface_banner },
    .{ .id = .select_all, .name = "Select All", .action = .select_all },
    // Undo/redo a pane or tab close (T1825). The core's own palette titles.
    .{ .id = .undo, .name = "Undo", .action = .undo },
    .{ .id = .redo, .name = "Redo", .action = .redo },
    .{ .id = .command_palette, .name = "Command Palette", .action = .toggle_command_palette },
    .{ .id = .find, .name = "Find", .action = .start_search },
    .{ .id = .find_next, .name = "Find Next", .action = .{ .navigate_search = .next } },
    .{ .id = .find_previous, .name = "Find Previous", .action = .{ .navigate_search = .previous } },
    .{ .id = .hide_find_bar, .name = "Hide Find Bar", .action = .end_search },
    .{ .id = .search_selection, .name = "Search Selection", .action = .search_selection },
    .{ .id = .jump_to_selection, .name = "Jump to Selection", .action = .scroll_to_selection },
    .{ .id = .increase_font_size, .name = "Increase Font Size", .action = .{ .increase_font_size = 1 } },
    .{ .id = .decrease_font_size, .name = "Decrease Font Size", .action = .{ .decrease_font_size = 1 } },
    .{ .id = .reset_font_size, .name = "Reset Font Size", .action = .reset_font_size },
    .{ .id = .scroll_page_up, .name = "Scroll Page Up", .action = .scroll_page_up },
    .{ .id = .scroll_page_down, .name = "Scroll Page Down", .action = .scroll_page_down },
    .{ .id = .scroll_to_top, .name = "Scroll to Top", .action = .scroll_to_top },
    .{ .id = .scroll_to_bottom, .name = "Scroll to Bottom", .action = .scroll_to_bottom },
    .{ .id = .clear_screen, .name = "Clear Screen", .action = .clear_screen },
    .{ .id = .reset_terminal, .name = "Reset Terminal", .action = .reset },
    .{ .id = .open_config, .name = "Open Config", .action = .open_config },
    .{ .id = .reload_config, .name = "Reload Config", .action = .reload_config },
    .{ .id = .check_for_updates, .name = "Check for Updates…", .action = .check_for_updates },
    // T1673. Listed only while an offer is pending (T1676) - Mac lists nothing
    // update-related unless an update is installable. The pair is Mac's
    // `updateOptions` verbatim (T1754): its title says the whole operation,
    // and the palette paints the pending version beside it as a badge, so the
    // static name need not carry it.
    .{ .id = .install_update, .name = "Update Ghoztty and Restart", .action = .new_window, .kind = .install_update, .when = .update_pending, .emphasis = true },
    .{ .id = .dismiss_update, .name = "Cancel or Skip Update", .action = .new_window, .kind = .dismiss_update, .when = .update_pending },
    .{ .id = .help, .name = "Ghoztty Help", .action = .new_window, .kind = .help },
    // T2591: the core's own palette title (`src/input/command.zig`), so this
    // row replaces the default rather than sitting beside it (`coversDefault`).
    .{ .id = .show_keyboard_shortcuts, .name = "Show Keyboard Shortcuts", .action = .show_keyboard_shortcuts, .keywords = "keys keybindings keybinds hotkeys cheat sheet help" },
    .{ .id = .about, .name = "About Ghoztty", .action = .new_window, .kind = .about },
    // Mac lists this in the application menu directly under About
    // (MainMenu.xib); Windows has no application menu, so it sits beside
    // About in Help. Name verbatim from Mac.
    .{ .id = .whats_new, .name = "What’s New in Ghoztty…", .action = .new_window, .kind = .whats_new },
    // Mac's palette title (TerminalCommandPalette.swift): opens the Agent
    // Integrations management window, not a blind install (T871). The
    // keywords are the words people search for it by (T2604: "skill" found
    // nothing, so a user with Claude Code installed later had no way in).
    .{ .id = .claude_integration, .name = "Set Up Agent Integrations…", .action = .new_window, .kind = .claude, .keywords = "skill skills claude copilot plugin hooks banner install integration" },
    // T4113: the user-initiated half of the crash reporter.
    .{ .id = .report_problem, .name = "Report a Problem…", .action = .new_window, .kind = .report_problem, .keywords = "bug feedback issue crash send log support" },
    // T1804, the pair Mac carries too (T1805): the first relaunches the app
    // and keeps every background session; the second restarts the background
    // process as well and asks first, naming what ends (`app_restart.zig`).
    .{ .id = .restart_app, .name = "Restart Ghoztty", .action = .new_window, .kind = .restart_app, .keywords = "relaunch reopen" },
    .{ .id = .restart_app_and_agent, .name = "Restart Ghoztty and Background Sessions", .action = .new_window, .kind = .restart_app_and_agent, .keywords = "relaunch reopen agent" },
    // T1068: listed only while a newer background process is waiting. Not
    // pinned and not emphasized: the wait costs the user nothing, so the row
    // must not compete with an app update for attention.
    .{ .id = .install_agent_update, .name = @import("agent_upgrade.zig").pending_palette_name, .action = .new_window, .kind = .install_agent_update, .when = .agent_update_pending, .keywords = "agent background session update" },
    .{ .id = .quit, .name = "Quit", .action = .quit, .quit_keep = true },
};

/// The words the "… with Shell" rows are also found by (T3751).
const shell_keywords = "profile powershell pwsh cmd bash wsl linux ubuntu";

/// Pixels a "Move Divider" command shifts a split by. Mac's menu items send
/// `moveSplitDivider*` with a 10pt step; `resize_split` takes pixels.
pub const DIVIDER_STEP: u16 = 10;

/// The registry entry for `id`.
pub fn get(id: Id) Command {
    // A linear scan over a comptime-known array; every caller is a menu
    // build or a single dispatch, so this is never hot.
    for (registry) |c| if (c.id == id) return c;
    unreachable; // exhaustiveness is asserted by a test below
}

/// The registry INDEX of `id`, which is also its command-palette index.
pub fn index(id: Id) usize {
    for (registry, 0..) |c, i| if (c.id == id) return i;
    unreachable;
}

/// Whether a `command-palette-entry` from the config is one of Ghostty's
/// built-in default commands that THIS registry already offers (T1752).
///
/// The config list is never just the user's: it starts as
/// `input.command.defaults` (~100 commands), and the user's own entries are
/// appended after them. Mac's palette IS that list, so every command appears
/// once. The win32 palette shows the registry first and the config list
/// below it, which listed each default the registry also carries twice —
/// "Change Window Title…" beside "Change Window Title...", and so on. Such a
/// default is hidden; the registry's row is the one that stays, since it
/// carries the Windows name, the menu wiring and the recency key.
///
/// Only an entry EQUAL to a default is hidden — same title, description and
/// action. A command the user wrote themselves always shows, even when it
/// performs an action the registry already has: they asked for that row by
/// name. A default the registry does NOT cover (a Ghostty command with no
/// Windows counterpart in the list) shows too, the way it does on Mac.
pub fn coversDefault(cmd: input.Command) bool {
    const tag = std.meta.activeTag(cmd.action);
    const covered = for (registry) |e| {
        if (e.kind != .binding) continue;
        if (std.meta.activeTag(e.action) != tag) continue;
        if (e.action.hash() == cmd.action.hash()) break true;
    } else false;
    if (!covered) return false;
    // Title first: a byte compare rules out nearly every default without
    // hashing an action, and this runs per config entry per keystroke.
    for (input.command.defaults) |d| {
        if (!std.mem.eql(u8, d.title, cmd.title)) continue;
        if (d.equal(cmd)) return true;
    }
    return false;
}

/// Binding actions the win32 apprt acknowledges and then does nothing with
/// (T1753) — App.performAction's "don't apply on Windows" arm, reached through
/// the core. A palette row running one of these is a row that does nothing, so
/// it is not listed: Mac's `Ghostty.Command.isSupported` does the same with its
/// own list (toggle_tab_overview, toggle_window_decorations,
/// show_gtk_inspector), and the two lists differ exactly where the frontends
/// do — win32 performs the first two, and has no secure input. (Undo and redo
/// left this list with T1825, which gave win32 its close undo.)
///
/// Implementing one of these on Windows means removing it here, which the
/// test below forces you to look at.
pub const unsupported_actions = [_]input.Binding.Action.Key{
    .toggle_secure_input, // macOS EnableSecureEventInput
    .show_gtk_inspector, // GTK-only
    .show_on_screen_keyboard, // GTK/mobile
    .inspector, // the terminal inspector overlay is not built on win32
};

/// Whether a `command-palette-entry` runs an action the win32 apprt actually
/// performs (T1753). Applied to every config entry, the user's own included,
/// the way Mac filters its whole list: a command that cannot do anything here
/// is not offered no matter who wrote it.
pub fn isSupported(cmd: input.Command) bool {
    const tag = std.meta.activeTag(cmd.action);
    for (unsupported_actions) |k| if (k == tag) return false;
    return true;
}

test "isSupported: each unsupported default is hidden, by name (T1753)" {
    // Every default carrying an unsupported action, named, so a new Ghostty
    // default for one of these (or a win32 implementation of one) shows up
    // here as a changed list rather than as a silent palette row.
    const expected = [_][]const u8{
        "Show On-Screen Keyboard",
        "Show the GTK Inspector",
        "Toggle Inspector",
        "Toggle Secure Input",
    };
    var hidden: [16][]const u8 = undefined;
    var n: usize = 0;
    for (input.command.defaults) |d| {
        if (isSupported(d)) continue;
        hidden[n] = d.title;
        n += 1;
    }
    const titles = hidden[0..n];
    std.mem.sortUnstable([]const u8, titles, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lt);
    try std.testing.expectEqual(expected.len, titles.len);
    for (expected, titles) |e, t| try std.testing.expectEqualStrings(e, t);
}

test "isSupported: every unsupported action has a default, and supported ones stay" {
    for (unsupported_actions) |k| {
        const found = for (input.command.defaults) |d| {
            if (std.meta.activeTag(d.action) == k) break true;
        } else false;
        try std.testing.expect(found);
    }
    // Actions Mac hides but win32 performs stay listed.
    try std.testing.expect(isSupported(.{ .action = .toggle_window_decorations, .title = "x" }));
    try std.testing.expect(isSupported(.{ .action = .toggle_tab_overview, .title = "x" }));
    try std.testing.expect(isSupported(.{ .action = .new_tab, .title = "x" }));
    // A user's own command running an unsupported action is hidden too.
    try std.testing.expect(!isSupported(.{ .action = .toggle_secure_input, .title = "My Secure Input" }));
    // Close undo is real on win32 (T1825).
    try std.testing.expect(isSupported(.{ .action = .undo, .title = "My Undo" }));
}

test "coversDefault: a default the registry already offers is hidden (T1752)" {
    // Every default whose action has a binding row in the registry.
    var hidden: usize = 0;
    for (input.command.defaults) |d| {
        if (coversDefault(d)) hidden += 1;
    }
    // The registry covers most of Ghostty's defaults; the bar is that it
    // covers SOME (the duplication the task was filed for) and not all.
    try std.testing.expect(hidden > 0);
    try std.testing.expect(hidden < input.command.defaults.len);

    // The specific pair T1671 saw adjacent in the palette.
    const d = for (input.command.defaults) |c| {
        if (c.action == .prompt_window_title) break c;
    } else return error.TestUnexpectedResult;
    try std.testing.expect(coversDefault(d));
}

test "coversDefault: a user's own command always shows, even for a covered action" {
    // Same action as the registry's "New Tab", but the user's own title.
    try std.testing.expect(!coversDefault(.{ .action = .new_tab, .title = "My New Tab" }));
    // An action the registry has no binding row for.
    try std.testing.expect(!coversDefault(.{ .action = .{ .text = "hello" }, .title = "Say hello" }));
}

test "coversDefault: a default with no registry counterpart still shows" {
    // Some default must survive, or the config list would add nothing but
    // the user's entries — which is fine, but Mac shows these, so do we.
    const survivor = for (input.command.defaults) |c| {
        if (!coversDefault(c)) break c;
    } else return error.TestUnexpectedResult;
    _ = survivor;
}

test "every Id appears exactly once in the registry" {
    inline for (@typeInfo(Id).@"enum".fields) |field| {
        const id: Id = @enumFromInt(field.value);
        var count: usize = 0;
        for (registry) |c| if (c.id == id) {
            count += 1;
        };
        try std.testing.expectEqual(@as(usize, 1), count);
    }
    // ...and the registry has no entries beyond the enum.
    try std.testing.expectEqual(@typeInfo(Id).@"enum".fields.len, registry.len);
}

test "get/index agree with the registry" {
    for (registry, 0..) |c, i| {
        try std.testing.expectEqual(i, index(c.id));
        try std.testing.expectEqualStrings(c.name, get(c.id).name);
    }
}

test "names are unique and non-empty" {
    for (registry, 0..) |a, i| {
        try std.testing.expect(a.name.len > 0);
        for (registry[i + 1 ..]) |b| {
            try std.testing.expect(!std.mem.eql(u8, a.name, b.name));
        }
    }
}

test "only the local kinds carry a placeholder action" {
    // `remote`/`activity`/`about`/`claude` have no binding to perform, so their
    // `action` is an unused placeholder and callers must not dispatch it.
    // Everything else is dispatched verbatim, so a placeholder there would
    // silently run the wrong command.
    for (registry) |c| switch (c.kind) {
        .binding => {},
        .remote,
        .activity,
        .about,
        .whats_new,
        .claude,
        .report_problem,
        .help,
        .viewer_open_file,
        .viewer_open_url,
        .viewer_open_browser,
        .install_update,
        .dismiss_update,
        .restart_app,
        .restart_app_and_agent,
        .install_agent_update,
        .with_shell,
        => try std.testing.expectEqual(
            input.Binding.Action.new_window,
            c.action,
        ),
    };
}

test "the viewer entries carry the Mac palette names verbatim (T396)" {
    // The names are cross-platform API surface: a user who reads the Mac
    // docs (or muscle-memory) types the same words into the win32 palette.
    try std.testing.expectEqualStrings("Viewer: Open File in Pane…", get(.viewer_open_file).name);
    try std.testing.expectEqualStrings("Viewer: Open URL in Pane…", get(.viewer_open_url).name);
    try std.testing.expectEqualStrings("Viewer: Open Browser Pane", get(.viewer_open_browser).name);
}

test "the update rows are listed only while an update is pending (T1676, T1754)" {
    for ([_]Id{ .install_update, .dismiss_update }) |id| {
        const c = get(id);
        try std.testing.expect(!available(c, .{}));
        try std.testing.expect(!available(c, .{ .update_pending = false }));
        try std.testing.expect(available(c, .{ .update_pending = true }));
    }
}

test "the update rows carry Mac's updateOptions titles and emphasis (T1754)" {
    // TerminalCommandPalette.swift `updateOptions`: the install row is titled
    // for the whole operation and emphasized; the dismiss row is plain.
    try std.testing.expectEqualStrings("Update Ghoztty and Restart", get(.install_update).name);
    try std.testing.expect(get(.install_update).emphasis);
    try std.testing.expectEqualStrings("Cancel or Skip Update", get(.dismiss_update).name);
    try std.testing.expect(!get(.dismiss_update).emphasis);
    // Install first, dismiss beneath it: the pinned section keeps this order.
    try std.testing.expect(index(.install_update) < index(.dismiss_update));
}

test "exactly the update rows are pinned, and only the install row is emphasized (T1754)" {
    for (registry) |c| {
        const is_update = c.id == .install_update or c.id == .dismiss_update;
        try std.testing.expectEqual(is_update, pinned(c));
        try std.testing.expectEqual(c.id == .install_update, c.emphasis);
    }
}

test "every other command is listed regardless of app state (T1676)" {
    // A condition is a deliberate per-command decision; one that crept onto
    // an ordinary command would make it vanish from the palette for no
    // visible reason. Extend this list when a new conditional row lands.
    for (registry) |c| {
        if (c.id == .install_update or c.id == .dismiss_update) continue;
        if (c.id == .install_agent_update) continue;
        if (c.kind == .with_shell) continue; // local windows only (T3751)
        try std.testing.expectEqual(Condition.always, c.when);
        try std.testing.expect(available(c, .{}));
        try std.testing.expect(available(c, .{ .update_pending = true }));
    }
}

test "the background-update row is listed only while one is waiting, and never pinned (T1068)" {
    const c = get(.install_agent_update);
    try std.testing.expect(!available(c, .{}));
    try std.testing.expect(!available(c, .{ .update_pending = true }));
    try std.testing.expect(available(c, .{ .agent_update_pending = true }));
    try std.testing.expect(!pinned(c));
    try std.testing.expect(!c.emphasis);
    try std.testing.expect(matches(c, "agent"));
    try std.testing.expect(matches(c, "background"));
}

test "the restart commands are found by restart and by relaunch (T1804)" {
    // The names are shared with Mac (T1805): a user who learned them on one
    // platform types the same words on the other.
    try std.testing.expectEqualStrings("Restart Ghoztty", get(.restart_app).name);
    try std.testing.expectEqualStrings("Restart Ghoztty and Background Sessions", get(.restart_app_and_agent).name);
    for ([_]Id{ .restart_app, .restart_app_and_agent }) |id| {
        const c = get(id);
        try std.testing.expect(matches(c, "restart"));
        try std.testing.expect(matches(c, "RELAUNCH"));
        try std.testing.expect(matches(c, ""));
        try std.testing.expect(!matches(c, "zzz"));
        // Always listed: a restart is wanted precisely when something is wrong.
        try std.testing.expect(available(c, .{}));
    }
    // The lossless one sorts first, so the cheaper row is the one seen first.
    try std.testing.expect(index(.restart_app) < index(.restart_app_and_agent));
}

test "agent finds the restart row by keyword only, and the setup row by title (T2173)" {
    try std.testing.expect(keywordOnly(get(.restart_app_and_agent), "agent"));
    try std.testing.expect(!keywordOnly(get(.claude_integration), "agent"));
    try std.testing.expect(matches(get(.claude_integration), "agent"));
    // A title match is never keyword-only, even when a keyword matches too.
    try std.testing.expect(!keywordOnly(get(.restart_app), "restart"));
    // Relaunch still finds both restart rows, through the keyword band.
    try std.testing.expect(keywordOnly(get(.restart_app), "relaunch"));
    try std.testing.expect(keywordOnly(get(.restart_app_and_agent), "relaunch"));
    try std.testing.expect(!keywordOnly(get(.restart_app), ""));
}

test "the agent setup row is found by the words people search for it by (T2604)" {
    const c = get(.claude_integration);
    for ([_][]const u8{ "skill", "Skills", "claude", "Copilot", "plugin", "hooks", "agent", "integration" }) |word| {
        try std.testing.expect(matches(c, word));
    }
    // "skill" is the report's word: no row but this one may answer it.
    for (registry) |other| {
        if (other.id == .claude_integration) continue;
        try std.testing.expect(!matches(other, "skill"));
    }
}

test "keywords never make an ordinary command match a stray word" {
    // Only the commands that declare keywords get the wider match.
    try std.testing.expect(!matches(get(.new_tab), "relaunch"));
    try std.testing.expect(matches(get(.new_tab), "new t"));
}

test "quit is the only quit_keep command" {
    for (registry) |c| {
        try std.testing.expectEqual(c.id == .quit, c.quit_keep);
    }
}

test "help_url points at this fork, never at upstream (T714)" {
    // The string-rename pass renamed the user-visible text and left the URLs
    // upstream; Mac caught that in 6ea66423f and Windows carried it for
    // another six weeks. A Help item that opens another project's docs is the
    // kind of defect that reads as correct in every screenshot.
    try std.testing.expect(std.mem.indexOf(u8, help_url, "ghostty.org") == null);
    try std.testing.expect(std.mem.indexOf(u8, help_url, "ghostty-org") == null);
    try std.testing.expect(std.mem.indexOf(u8, help_url, "ghoztty") != null);
    // The Help item and the About box's Docs link are the SAME destination.
    try std.testing.expectEqualStrings(@import("about_links.zig").docs_url, help_url);
}

test "the four '… with Shell' rows: one per target, local windows only (T3751)" {
    var seen = std.EnumSet(ShellTarget).initEmpty();
    for (registry) |c| {
        if (c.kind != .with_shell) continue;
        try std.testing.expect(!seen.contains(c.shell_target));
        seen.insert(c.shell_target);
        try std.testing.expectEqual(Condition.local_window, c.when);
        try std.testing.expect(available(c, .{}));
        try std.testing.expect(!available(c, .{ .local_window = false }));
        try std.testing.expect(std.mem.endsWith(u8, c.name, "with Shell…"));
        // Found by a shell's name, behind every title match.
        try std.testing.expect(keywordOnly(c, "wsl"));
        try std.testing.expect(!pinned(c));
    }
    try std.testing.expectEqual(@as(usize, 4), seen.count());
    // Every other command is listed in a remote window as before.
    for (registry) |c| {
        if (c.kind == .with_shell) continue;
        try std.testing.expectEqual(available(c, .{}), available(c, .{ .local_window = false }));
    }
}

test "ShellTarget.prompt names what the pick opens (T3751)" {
    try std.testing.expect(std.mem.indexOf(u8, ShellTarget.new_tab.prompt(), "tab") != null);
    try std.testing.expect(std.mem.indexOf(u8, ShellTarget.new_window.prompt(), "window") != null);
    try std.testing.expect(std.mem.indexOf(u8, ShellTarget.split_right.prompt(), "right") != null);
    try std.testing.expect(std.mem.indexOf(u8, ShellTarget.split_down.prompt(), "down") != null);
}
