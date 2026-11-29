//! The `settings` IPC action (T2675): open the Settings window, drive its
//! search, page, filter, fields, Reset and value chips, and read back the
//! rows it paints - the seam `test/win32/settings-window.ps1` is built on.
//!
//! Debug builds only, like `shortcut-guide`: the CLI verb list is a
//! cross-platform surface (T141) and this is instrumentation with one
//! consumer. Every op calls the same function a click or a key calls
//! (`beginEdit` + `commitEdit` is exactly what clicking a field, typing and
//! pressing Enter does), so the seam exercises the window's own paths.
//!
//! ```
//! {"action":"settings","arguments":["--op=action"]}      (performs open_config)
//! {"action":"settings","arguments":["--op=open"]}
//! {"action":"settings","arguments":["--op=state","--query=font"]}
//! {"action":"settings","arguments":["--op=state","--filter=changed"]}
//! {"action":"settings","arguments":["--op=set","--key=font-size","--value=15"]}
//! {"action":"settings","arguments":["--op=add","--key=font-family","--value=Consolas"]}
//! {"action":"settings","arguments":["--op=remove","--key=font-family","--index=0"]}
//! {"action":"settings","arguments":["--op=reset","--key=font-size"]}
//! {"action":"settings","arguments":["--op=doc","--key=font-size"]}
//! {"action":"settings","arguments":["--op=shot","--path=C:\\t\\s.png"]}
//! {"action":"settings","arguments":["--op=theme-mode","--value=true"]}   (Use: light & dark)
//! {"action":"settings","arguments":["--op=theme-pick","--key=dark","--value=Catppuccin Mocha"]}
//! {"action":"settings","arguments":["--op=theme-tab","--value=dark"]}       (a tab click)
//! {"action":"settings","arguments":["--op=theme-filter","--value=mocha"]}  (typing in the filter field)
//! {"action":"settings","arguments":["--op=theme-all"]}                     (All N themes...)
//!   a tile's click is --op=click --value=theme_tile:<name> after a shot;
//!   "theme" adds tab, filter, show_all, kind_total, matched, more, selected
//!   and tiles (the names in tile order)
//! {"action":"settings","arguments":["--op=close"]}
//! Advanced > Config file and the toast (T2676):
//! {"action":"settings","arguments":["--op=restore","--index=0"]}  (newest backup, confirmed)
//! {"action":"settings","arguments":["--op=undo"]}                 (the toast's Undo)
//! {"action":"settings","arguments":["--op=show_change"]}          (Show / Hide Change)
//! {"action":"settings","arguments":["--op=dismiss"]}              (the toast's x)
//! {"action":"settings","arguments":["--op=toast_ms","--value=600000"]}
//! {"action":"settings","arguments":["--op=toast_motion","--value=off"]}    (on / off / system - T2684)
//!   -> "toast" adds "leaving" (sliding away now), and "toast_motion":
//!      {"animates","leaving","completed","instant","frames":[[drop,alpha],...]}
//!      describes the last timed-out exit: the frames it painted
//! The live sections (T2680):
//! {"action":"settings","arguments":["--op=check_updates"]}   (Updates' Check for Updates...)
//! {"action":"settings","arguments":["--op=click","--value=pane_style:flat"]}
//!   (clicks the PAINTED hit of that kind and key at its centre - run --op=shot
//!   first so the page has painted; ok=false when no such hit is on screen)
//! {"action":"settings","arguments":["--op=hover","--value=theme_tile:Dracula"]}
//!   (T2699: rests the pointer on that painted hit through the mouse-move
//!   path and runs the hover delay out at once; the state's "tip" is then
//!   the tooltip's words. --value=none is the pointer leaving the window)
//! {"action":"settings","arguments":["--op=hover","--key=theme"]}
//!   (T2700: moves the pointer over that row - `theme` is Appearance's Use
//!   band - through the window's mouse-move path and repaints, so a row's
//!   hover-only Reset is painted for a following --op=click reset:<key>)
//!   -> adds "live":{"agent":{"running","pid","sessions","running_build","bundled_build","pipe"},
//!        "version","last_check_ms","remote":{"snapped","fetching","fetched",
//!        "account","email","title","caption","machines":[{"id","name",
//!        "presence","working_directory","shell","caption"}]}} and
//!        "hits":[{"kind","key"}] (painted check_updates / pane_style /
//!        new_remote_window / host_settings hits; T2686 adds remote and the
//!        last two - --value=host_settings:<device id> opens Host Settings...)
//! The curated controls (T2681) - each through the function its gesture calls:
//! {"action":"settings","arguments":["--op=slide","--key=unfocused-split-opacity","--value=0.6"]}  (a slider's release)
//! {"action":"settings","arguments":["--op=step","--key=macos-pane-min-width","--value=up"]}        (a stepper arrow)
//! {"action":"settings","arguments":["--op=flag","--key=shell-integration-features","--value=sudo:true"]}
//! {"action":"settings","arguments":["--op=color","--key=cursor-color","--value=#ff8800"]}         (the color dialog's pick)
//! {"action":"settings","arguments":["--op=shell","--key=command","--value=cmd.exe /K"]}           (a shell pick / Other...)
//! {"action":"settings","arguments":["--op=choose","--key=font-family","--value=Consolas"]}  (T3766: the Font menu's pick; "" is Default)
//! {"action":"settings","arguments":["--op=list-add","--key=font-family","--value=Segoe UI Emoji"]}
//! {"action":"settings","arguments":["--op=list-remove","--key=font-family","--index=0"]}
//! {"action":"settings","arguments":["--op=typing","--key=shell-working-directory","--value=pwsh=~"]}
//!   (T3770: types into the field without Enter; ok=false when the row shows a problem)
//!   (a curated list row's chips; on the Font row its fallback chips, so
//!   index 0 is the file's SECOND value); the Font row's state adds
//!   "choices":[{value,label}], "subtitle" (the not-installed warning),
//!   "fallback" ("+N fallback" or null), "fallback_tooltip",
//!   "fallback_painted", "fallback_chips" and "other_visible"
//!   (T2699: the state's "tip" is the open hover tooltip's words, "" when
//!   none is up; the theme block's "tile_tips" / "tab_tips" are the hover
//!   help of each painted tile and tab, in "painted_tiles" order)
//! {"action":"settings","arguments":["--op=shells"]}   (T3750: the shell list the Shell menu offers; no window needed)
//!   -> {"success":true,"data":{"shells":[{"label","command","spec"}]}}
//!   a stepper / megabytes row's --op=set types into its field (the number /
//!   the MB); a curated row reports "display" (what its control shows) and a
//!   flags row "flags":[{"name","on"}]
//! {"action":"settings","arguments":["--op=open_editor"]}  / reveal_file / open_source --index / backups_folder / current_file
//!   -> adds "advanced":{"path","target","sources":[{"path","name","kind"}],"backups":[{"path","label"}],
//!        "backed_up","file_error","show_file","last_shell"} and
//!        "toast":{"message","detail","removed","added","expanded","refused"} (null when none)
//!   -> {"success":true,"data":{"open":true,"page":"advanced","filter":"all",
//!        "query":"","searching":false,"total":190,"matched":190,
//!        "file":"...\\config-debug.ghostty","editing":null,"doc":null,
//!        "rows":[{"key":"font-size","value":"15","modified":true,
//!                 "set_in_file":true,"repeatable":false,"readonly":false,
//!                 "override":null,"problem":null,"values":["..."]}, ...]}}
//! ```
const std = @import("std");
const Allocator = std.mem.Allocator;

const build_config = @import("../../build_config.zig");
const App = @import("App.zig");
const ipc_capture = @import("ipc_capture.zig");
const SettingsWindow = @import("SettingsWindow.zig");
const settings_pages = @import("settings_pages.zig");
const settings_advanced = @import("settings_advanced.zig");
const settings_live = @import("settings_live.zig");
const SettingsModel = @import("SettingsModel.zig");
const theme_catalog = @import("theme_catalog.zig");
const settings_controls = @import("settings_controls.zig");
const settings_preview = @import("settings_preview.zig");
const preview_view = @import("settings_preview_view.zig");
const kb_view = @import("settings_kbfocus_view.zig");

const errorResponse = ipc_capture.errorResponse;

pub const enabled = build_config.is_debug;

pub const Op = enum {
    action,
    open,
    close,
    state,
    set,
    add,
    remove,
    reset,
    doc,
    escape,
    shot,
    toggle,
    choose,
    reveal,
    restore,
    undo,
    show_change,
    dismiss,
    toast_ms,
    toast_motion,
    open_editor,
    reveal_file,
    open_source,
    backups_folder,
    current_file,
    @"theme-mode",
    @"theme-pick",
    // The tile grid (T2682).
    @"theme-tab",
    @"theme-filter",
    @"theme-all",
    // The live sections (T2680).
    check_updates,
    click,
    // The pointer resting on a painted hit (T2699): --value=<kind>:<key>
    // like click, the hover delay run out at once; --value=none leaves.
    // Or over a row (T2700): --key=<key>, `theme` for Appearance's Use
    // band, so its hover-only Reset paints.
    hover,
    // A key through the window's own key path (T2678): --value=tab,
    // shift-tab, space, enter or escape.
    key,
    // The curated controls (T2681).
    slide,
    step,
    flag,
    color,
    shell,
    // The shell list every picker offers (T3750).
    shells,
    // A curated list row's chips; on the Font row, its fallbacks (T3766).
    @"list-add",
    @"list-remove",
    // Typing into a field without Enter: the as-you-type check (T3770).
    typing,
    // The per-shell folder table (T3910): "Add a Shell..."'s pick
    // (--value=<spec>), a row's folder field (--index), a row's shell
    // picker (--index --value=<spec>) and its remove button (--index).
    @"shell-folder-add",
    @"shell-folder-edit",
    @"shell-folder-shell",
    @"shell-folder-remove",
};

/// The Font row (T3766): a curated `.font` control.
fn isFontRow(key: []const u8) bool {
    const row = settings_pages.rowFor(key) orelse return false;
    return row.control == .font;
}

pub const Request = struct {
    op: Op,
    query: ?[]const u8 = null,
    filter: ?SettingsWindow.Filter = null,
    page: ?SettingsWindow.PageId = null,
    key: ?[]const u8 = null,
    value: ?[]const u8 = null,
    index: ?usize = null,
    path: ?[]const u8 = null,
};

pub const ParseError = error{ MissingOp, BadOp, BadFilter, BadPage, BadNumber };

pub fn parse(arguments: ?[]const []const u8) ParseError!Request {
    var req: Request = .{ .op = .state };
    var have_op = false;
    if (arguments) |args| for (args) |arg| {
        if (std.mem.startsWith(u8, arg, "--op=")) {
            req.op = std.meta.stringToEnum(Op, arg["--op=".len..]) orelse return error.BadOp;
            have_op = true;
        } else if (std.mem.startsWith(u8, arg, "--query=")) {
            req.query = arg["--query=".len..];
        } else if (std.mem.startsWith(u8, arg, "--filter=")) {
            req.filter = std.meta.stringToEnum(SettingsWindow.Filter, arg["--filter=".len..]) orelse return error.BadFilter;
        } else if (std.mem.startsWith(u8, arg, "--page=")) {
            req.page = std.meta.stringToEnum(SettingsWindow.PageId, arg["--page=".len..]) orelse return error.BadPage;
        } else if (std.mem.startsWith(u8, arg, "--key=")) {
            req.key = arg["--key=".len..];
        } else if (std.mem.startsWith(u8, arg, "--value=")) {
            req.value = arg["--value=".len..];
        } else if (std.mem.startsWith(u8, arg, "--index=")) {
            req.index = std.fmt.parseInt(usize, arg["--index=".len..], 10) catch return error.BadNumber;
        } else if (std.mem.startsWith(u8, arg, "--path=")) {
            req.path = arg["--path=".len..];
        }
    };
    if (!have_op) return error.MissingOp;
    return req;
}

const op_list = blk: {
    var out: []const u8 = "";
    for (std.meta.fieldNames(Op), 0..) |n, i| out = out ++ (if (i == 0) "" else "|") ++ n;
    break :blk out;
};

pub fn handle(app: *App, alloc: Allocator, arguments: ?[]const []const u8) Allocator.Error![]u8 {
    const req = parse(arguments) catch |err| return switch (err) {
        error.MissingOp => errorResponse(alloc, "--op=<" ++ op_list ++ "> is required", .{}),
        error.BadOp => errorResponse(alloc, "--op must be one of " ++ op_list, .{}),
        error.BadFilter => errorResponse(alloc, "--filter must be all, changed or uncovered", .{}),
        error.BadPage => errorResponse(alloc, "--page must name a Settings page", .{}),
        error.BadNumber => errorResponse(alloc, "--index must be a non-negative integer", .{}),
    };

    switch (req.op) {
        // The real action, exactly as Ctrl+, / the menu item fire it.
        .action => _ = app.performAction(.app, .open_config, {}) catch |err|
            return errorResponse(alloc, "open_config failed ({s})", .{@errorName(err)}),
        .open => SettingsWindow.open(app, if (app.windows.items.len > 0) app.windows.items[0] else null),
        .close => {
            // The title bar's X: a refused value in the field holds the
            // window open (T3907); the response's state says so.
            if (SettingsWindow.current()) |cw| cw.requestClose();
            return try stateResponse(alloc, SettingsWindow.current(), null);
        },
        .shells => return try shellsResponse(alloc),
        else => {},
    }
    const w = SettingsWindow.current() orelse
        return errorResponse(alloc, "the Settings window is not open", .{});
    // The window shows before its theme catalog has been read (T3664); every
    // op here reads or acts on the real catalog, so wait for it. `opened`
    // below still reports what the open itself did.
    w.waitThemes();

    if (req.page) |pg| w.setPage(pg);
    if (req.filter) |f| w.setFilter(f);
    if (req.query) |q| w.setQuery(q);

    var ok: ?bool = null;
    var undo_result: ?SettingsModel.UndoResult = null;
    switch (req.op) {
        .set, .add => {
            const key = req.key orelse return errorResponse(alloc, "--key is required for --op={s}", .{@tagName(req.op)});
            const value = req.value orelse return errorResponse(alloc, "--value is required for --op={s}", .{@tagName(req.op)});
            if (!w.beginEdit(key)) {
                ok = false;
            } else {
                w.setFieldText(value);
                w.commitEdit();
                ok = w.editingKey() == null and w.model.problem(key) == null;
            }
        },
        .remove => {
            const key = req.key orelse return errorResponse(alloc, "--key is required for --op=remove", .{});
            ok = w.removeValue(key, req.index orelse 0);
        },
        .reset => {
            const key = req.key orelse return errorResponse(alloc, "--key is required for --op=reset", .{});
            ok = w.resetKey(key);
        },
        .doc => {
            const key = req.key orelse return errorResponse(alloc, "--key is required for --op=doc", .{});
            w.toggleDoc(key);
        },
        // A curated switch / popup pick / "<Page> >" link - the same
        // functions the clicks call (the popup's menu is the only part not
        // driven, since TrackPopupMenu is modal).
        .toggle => {
            const key = req.key orelse return errorResponse(alloc, "--key is required for --op=toggle", .{});
            ok = w.toggleKey(key);
        },
        .choose => {
            const key = req.key orelse return errorResponse(alloc, "--key is required for --op=choose", .{});
            // The Font picker's item (T3766): what its menu's pick calls.
            ok = if (isFontRow(key)) w.pickFont(req.value orelse "") else w.chooseValue(key, req.value orelse "");
        },
        // A curated list row's chips (the GTK seam's names): on the Font
        // row they are the fallbacks, so index 0 is the file's SECOND value.
        .@"list-add" => {
            const key = req.key orelse return errorResponse(alloc, "--key is required for --op=list-add", .{});
            const value = req.value orelse return errorResponse(alloc, "--value is required for --op=list-add", .{});
            if (!w.beginEdit(key)) {
                ok = false;
            } else {
                w.setFieldText(value);
                w.commitEdit();
                ok = w.editingKey() == null and w.model.problem(key) == null;
            }
        },
        // T3770: what typing into the field does before Enter - the field
        // stays open, and "problem" is what the row shows as you type.
        .typing => {
            const key = req.key orelse return errorResponse(alloc, "--key is required for --op=typing", .{});
            if (!w.beginEdit(key)) {
                ok = false;
            } else {
                w.setFieldText(req.value orelse "");
                ok = w.model.problem(key) == null;
            }
        },
        .@"shell-folder-add" => {
            const spec = req.value orelse return errorResponse(alloc, "--value=<shell spec> is required for --op=shell-folder-add", .{});
            ok = w.addShellFolderRow(spec);
        },
        .@"shell-folder-edit" => ok = w.editShellFolderRow(req.index orelse 0),
        .@"shell-folder-shell" => {
            const spec = req.value orelse return errorResponse(alloc, "--value=<shell spec> is required for --op=shell-folder-shell", .{});
            ok = w.pickShellFolderShell(req.index orelse 0, spec);
        },
        .@"shell-folder-remove" => ok = w.removeShellFolderRow(req.index orelse 0),
        .@"list-remove" => {
            const key = req.key orelse return errorResponse(alloc, "--key is required for --op=list-remove", .{});
            ok = if (isFontRow(key)) w.removeFallback(req.index orelse 0) else w.removeValue(key, req.index orelse 0);
        },
        .reveal => {
            const key = req.key orelse return errorResponse(alloc, "--key is required for --op=reveal", .{});
            ok = w.reveal(key);
        },
        // Appearance > Theme: the "Use" popup's pick, and a theme menu's pick.
        .@"theme-mode" => {
            const v = req.value orelse return errorResponse(alloc, "--value=true|false is required for --op=theme-mode", .{});
            ok = w.setThemeFollows(std.mem.eql(u8, v, "true"));
        },
        .@"theme-pick" => {
            const slot = std.meta.stringToEnum(theme_catalog.Slot, req.key orelse "light") orelse
                return errorResponse(alloc, "--key must be light or dark for --op=theme-pick", .{});
            const name = req.value orelse return errorResponse(alloc, "--value=<theme name> is required for --op=theme-pick", .{});
            ok = w.pickTheme(name, slot);
        },
        // The tile grid: a tab click, typing in the filter, All N themes...
        .@"theme-tab" => {
            const tab = std.meta.stringToEnum(SettingsWindow.ThemeTab, req.value orelse "") orelse
                return errorResponse(alloc, "--value must be light or dark for --op=theme-tab", .{});
            w.setThemeTab(tab);
        },
        .@"theme-filter" => w.setThemeFilter(req.value orelse ""),
        .@"theme-all" => w.showAllThemes(),
        .escape => {
            // Esc, as the window handles it: field, then search, then close.
            if (w.editingKey() != null) w.cancelEdit() else if (w.search.len > 0) w.setQuery("") else {
                SettingsWindow.closeAll();
                return try stateResponse(alloc, null, null);
            }
        },
        .restore => ok = w.restoreBackupAt(req.index orelse 0),
        .undo => undo_result = w.undoLast(),
        .show_change => w.toggleToastChange(),
        .dismiss => w.dismissToast(),
        .toast_ms => {
            const v = req.value orelse return errorResponse(alloc, "--value=<ms> is required for --op=toast_ms", .{});
            w.toast_ms = std.fmt.parseInt(u32, v, 10) catch return errorResponse(alloc, "--value must be a number of milliseconds", .{});
        },
        .toast_motion => {
            const v = req.value orelse "";
            w.toast_motion_override = if (std.mem.eql(u8, v, "on"))
                true
            else if (std.mem.eql(u8, v, "off"))
                false
            else if (std.mem.eql(u8, v, "system"))
                null
            else
                return errorResponse(alloc, "--value must be on, off or system for --op=toast_motion", .{});
        },
        .open_editor => w.openEditor(),
        .reveal_file => w.revealConfigFile(),
        .open_source => w.openSource(req.index orelse 0),
        .backups_folder => w.showBackupsFolder(),
        .current_file => w.toggleCurrentFile(),
        .check_updates => w.checkForUpdates(),
        .slide => {
            const key = req.key orelse return errorResponse(alloc, "--key is required for --op=slide", .{});
            const v = std.fmt.parseFloat(f64, req.value orelse "") catch return errorResponse(alloc, "--value=<number> is required for --op=slide", .{});
            ok = w.slideTo(key, v);
        },
        .step => {
            const key = req.key orelse return errorResponse(alloc, "--key is required for --op=step", .{});
            const v = req.value orelse "up";
            ok = w.stepKey(key, if (std.mem.eql(u8, v, "down")) -1 else 1);
        },
        .flag => {
            const key = req.key orelse return errorResponse(alloc, "--key is required for --op=flag", .{});
            const v = req.value orelse return errorResponse(alloc, "--value=<flag>:true|false is required for --op=flag", .{});
            const colon = std.mem.indexOfScalar(u8, v, ':') orelse return errorResponse(alloc, "--value must be <flag>:true|false", .{});
            ok = w.setFlag(key, v[0..colon], std.mem.eql(u8, v[colon + 1 ..], "true"));
        },
        .color => {
            const key = req.key orelse return errorResponse(alloc, "--key is required for --op=color", .{});
            const rgb = @import("settings_controls.zig").parseHex(req.value orelse "") orelse return errorResponse(alloc, "--value=#rrggbb is required for --op=color", .{});
            ok = w.applyColor(key, rgb);
        },
        .shell => {
            const key = req.key orelse return errorResponse(alloc, "--key is required for --op=shell", .{});
            ok = w.chooseShell(key, req.value orelse "");
        },
        .click => {
            const v = req.value orelse return errorResponse(alloc, "--value=<kind>:<key> is required for --op=click", .{});
            const colon = std.mem.indexOfScalar(u8, v, ':');
            const kind = std.meta.stringToEnum(SettingsWindow.Hit.Kind, if (colon) |c| v[0..c] else v) orelse
                return errorResponse(alloc, "--value must start with a hit kind", .{});
            ok = w.clickHit(kind, if (colon) |c| v[c + 1 ..] else "");
        },
        .hover => {
            if (req.key) |key| {
                ok = w.hoverRow(key);
                w.paintNow();
            } else {
                const v = req.value orelse return errorResponse(alloc, "--value=<kind>:<key> or none, or --key=<row>, is required for --op=hover", .{});
                if (std.mem.eql(u8, v, "none")) {
                    w.hoverNone();
                    ok = true;
                } else {
                    const colon = std.mem.indexOfScalar(u8, v, ':');
                    const kind = std.meta.stringToEnum(SettingsWindow.Hit.Kind, if (colon) |c| v[0..c] else v) orelse
                        return errorResponse(alloc, "--value must start with a hit kind", .{});
                    ok = w.hoverHit(kind, if (colon) |c| v[c + 1 ..] else "");
                }
            }
        },
        .key => {
            const v = req.value orelse return errorResponse(alloc, "--value=<tab|shift-tab|space|enter|escape> is required for --op=key", .{});
            const Key = enum { tab, @"shift-tab", space, enter, escape };
            const k = std.meta.stringToEnum(Key, v) orelse
                return errorResponse(alloc, "--value must be tab, shift-tab, space, enter or escape", .{});
            const vk: u16 = switch (k) {
                .tab, .@"shift-tab" => 0x09,
                .space => 0x20,
                .enter => 0x0D,
                .escape => 0x1B,
            };
            ok = w.pressKey(vk, k == .@"shift-tab");
            // Esc can close the window, as it does from the keyboard.
            if (SettingsWindow.current() == null) return try stateResponse(alloc, null, null);
            w.paintNow();
        },
        .shot => {
            const path = req.path orelse return errorResponse(alloc, "--path=<file.png> is required for --op=shot", .{});
            w.snapshot(alloc, path) catch |err| return errorResponse(alloc, "shot failed ({s})", .{@errorName(err)});
        },
        else => {},
    }
    return try stateResponseUndo(alloc, SettingsWindow.current(), ok, undo_result);
}

/// `--op=shells`: `SettingsWindow.installedShells`, the list the Shell menu
/// builds when it opens, in its order.
fn shellsResponse(alloc: Allocator) Allocator.Error![]u8 {
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const entries = try SettingsWindow.installedShells(alloc, arena_state.allocator());
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    var jws: std.json.Stringify = .{ .writer = &out.writer };
    (struct {
        fn write(j: *std.json.Stringify, list: []const @import("settings_controls.zig").ShellEntry) !void {
            try j.beginObject();
            try j.objectField("success");
            try j.write(true);
            try j.objectField("data");
            try j.beginObject();
            try j.objectField("shells");
            try j.beginArray();
            for (list) |e| {
                try j.beginObject();
                try j.objectField("label");
                try j.write(e.label);
                try j.objectField("command");
                try j.write(e.command);
                try j.objectField("spec");
                try j.write(e.spec);
                try j.endObject();
            }
            try j.endArray();
            try j.endObject();
            try j.endObject();
        }
    }).write(&jws, entries) catch return error.OutOfMemory;
    return out.toOwnedSlice();
}

fn stateResponse(alloc: Allocator, w_opt: ?*SettingsWindow, ok: ?bool) Allocator.Error![]u8 {
    return stateResponseUndo(alloc, w_opt, ok, null);
}

fn stateResponseUndo(alloc: Allocator, w_opt: ?*SettingsWindow, ok: ?bool, undo: ?SettingsModel.UndoResult) Allocator.Error![]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    var jws: std.json.Stringify = .{ .writer = &out.writer };
    writeState(&jws, alloc, w_opt, ok, undo) catch {};
    return out.toOwnedSlice();
}

/// Advanced > Config file and the toast, as the window paints them.
fn writeAdvanced(jws: *std.json.Stringify, w: *SettingsWindow) !void {
    try jws.objectField("advanced");
    try jws.beginObject();
    try jws.objectField("path");
    try jws.write(w.main_path);
    try jws.objectField("target");
    try jws.write(w.target_display);
    try jws.objectField("sources");
    try jws.beginArray();
    for (w.otherSources()) |src| {
        try jws.beginObject();
        try jws.objectField("path");
        try jws.write(src.path);
        try jws.objectField("name");
        try jws.write(src.name());
        try jws.objectField("kind");
        try jws.write(settings_advanced.sourceKind(src).tag());
        try jws.endObject();
    }
    try jws.endArray();
    try jws.objectField("backups");
    try jws.beginArray();
    var label_buf: [64]u8 = undefined;
    for (w.backups()) |b| {
        try jws.beginObject();
        try jws.objectField("path");
        try jws.write(b);
        try jws.objectField("label");
        try jws.write(settings_advanced.backupLabel(&label_buf, b));
        try jws.endObject();
    }
    try jws.endArray();
    try jws.objectField("backed_up");
    try jws.write(w.store.backup_path != null);
    try jws.objectField("file_error");
    try jws.write(w.model.file_error);
    try jws.objectField("show_file");
    try jws.write(w.show_file);
    try jws.objectField("last_shell");
    try jws.write(w.last_shell);
    try jws.endObject();

    try jws.objectField("toast");
    if (w.model.last_change) |c| {
        try jws.beginObject();
        try jws.objectField("message");
        try jws.write(c.message);
        try jws.objectField("detail");
        try jws.write(settings_advanced.toastDetail(c.backed_up_to != null));
        try jws.objectField("removed");
        try jws.write(c.removed);
        try jws.objectField("added");
        try jws.write(c.added);
        try jws.objectField("expanded");
        try jws.write(w.toast_expanded);
        try jws.objectField("refused");
        try jws.write(w.toast_refused);
        try jws.objectField("leaving");
        try jws.write(w.toast_leave_start != null);
        try jws.endObject();
    } else try jws.write(null);

    const tr = &w.toast_trace;
    try jws.objectField("toast_motion");
    try jws.beginObject();
    try jws.objectField("animates");
    try jws.write(w.toastAnimates());
    try jws.objectField("leaving");
    try jws.write(w.toast_leave_start != null);
    try jws.objectField("completed");
    try jws.write(tr.completed);
    try jws.objectField("instant");
    try jws.write(tr.instant);
    try jws.objectField("frames");
    try jws.beginArray();
    for (tr.frames[0..tr.len]) |fr| {
        try jws.beginArray();
        try jws.write(fr[0]);
        try jws.write(fr[1]);
        try jws.endArray();
    }
    try jws.endArray();
    try jws.endObject();
}

/// The live sections' snapshot and their painted hits (T2680).
fn writeLive(jws: *std.json.Stringify, w: *SettingsWindow) !void {
    const a = w.live_agent;
    try jws.objectField("live");
    try jws.beginObject();
    try jws.objectField("agent");
    try jws.beginObject();
    try jws.objectField("running");
    try jws.write(a.running);
    try jws.objectField("pid");
    try jws.write(a.pid);
    try jws.objectField("sessions");
    try jws.write(a.sessions);
    try jws.objectField("running_build");
    try jws.write(a.running_build);
    try jws.objectField("bundled_build");
    try jws.write(a.bundled_build);
    try jws.objectField("pipe");
    try jws.write(a.pipe);
    try jws.endObject();
    try jws.objectField("version");
    try jws.write(build_config.version_string);
    try jws.objectField("last_check_ms");
    try jws.write(w.app.update_last_check_ms);
    // Remote Machines (T2686): the account and every row as painted.
    const rm = &w.remote;
    try jws.objectField("remote");
    try jws.beginObject();
    try jws.objectField("snapped");
    try jws.write(rm.snapped);
    try jws.objectField("fetching");
    try jws.write(rm.fetching);
    try jws.objectField("fetched");
    try jws.write(rm.fetched);
    try jws.objectField("account");
    try jws.write(@tagName(rm.account));
    try jws.objectField("email");
    try jws.write(rm.email);
    var tb: [160]u8 = undefined;
    try jws.objectField("title");
    try jws.write(settings_live.accountTitle(&tb, rm.account, rm.email));
    try jws.objectField("caption");
    try jws.write(settings_live.accountCaption(rm.account));
    try jws.objectField("machines");
    try jws.beginArray();
    for (rm.machines) |m| {
        var cb: [1100]u8 = undefined;
        try jws.beginObject();
        try jws.objectField("id");
        try jws.write(m.id);
        try jws.objectField("name");
        try jws.write(m.name);
        try jws.objectField("presence");
        try jws.write(@tagName(m.presence));
        try jws.objectField("working_directory");
        try jws.write(m.working_directory);
        try jws.objectField("shell");
        try jws.write(m.shell);
        try jws.objectField("caption");
        try jws.write(settings_live.machineCaption(&cb, m));
        try jws.endObject();
    }
    try jws.endArray();
    try jws.endObject();
    try jws.endObject();
    try jws.objectField("hits");
    try jws.beginArray();
    for (w.hits.items) |h| switch (h.kind) {
        .check_updates, .pane_style, .slider, .step_up, .step_down, .color_well, .color_reset, .flag, .choice, .new_remote_window, .host_settings => {
            try jws.beginObject();
            try jws.objectField("kind");
            try jws.write(@tagName(h.kind));
            try jws.objectField("key");
            try jws.write(h.key);
            try jws.endObject();
        },
        else => {},
    };
    try jws.endArray();
}

/// Appearance's live preview (T2683): what it draws with now, and what the
/// last paint drew - the face GDI picked, the caption, the card, the cursor.
fn writePreview(jws: *std.json.Stringify, w: *SettingsWindow) !void {
    var arena_state = std.heap.ArenaAllocator.init(w.gpa);
    defer arena_state.deinit();
    const in = preview_view.inputs(w, arena_state.allocator());
    var hex_buf: [7]u8 = undefined;
    var cap_buf: [160]u8 = undefined;
    try jws.objectField("preview");
    try jws.beginObject();
    try jws.objectField("theme");
    try jws.write(in.theme_name);
    try jws.objectField("from_catalog");
    try jws.write(in.from_catalog);
    try jws.objectField("background");
    try jws.write(settings_controls.formatHex(&hex_buf, in.background.hex()));
    try jws.objectField("foreground");
    try jws.write(settings_controls.formatHex(&hex_buf, in.foreground.hex()));
    try jws.objectField("cursor_color");
    try jws.write(settings_controls.formatHex(&hex_buf, in.cursor.hex()));
    try jws.objectField("family");
    try jws.write(in.family);
    try jws.objectField("size");
    try jws.write(in.size);
    try jws.objectField("opacity");
    try jws.write(in.opacity);
    try jws.objectField("pad_x");
    try jws.write(in.pad_x);
    try jws.objectField("pad_y");
    try jws.write(in.pad_y);
    try jws.objectField("elevated");
    try jws.write(in.elevated);
    try jws.objectField("ligatures");
    try jws.write(in.ligatures);
    try jws.objectField("cursor_style");
    try jws.write(@tagName(in.cursor_style));
    try jws.objectField("blink");
    try jws.write(in.blink);
    try jws.objectField("cursor_opacity");
    try jws.write(in.cursor_opacity);
    try jws.objectField("caption");
    try jws.write(settings_preview.caption(&cap_buf, &in));
    // The last paint.
    try jws.objectField("painted");
    try jws.write(w.preview_rect != null);
    try jws.objectField("rect");
    if (w.preview_rect) |r| try writeRect(jws, r) else try jws.write(null);
    try jws.objectField("cursor_rect");
    if (w.preview_cursor_rect) |r| try writeRect(jws, r) else try jws.write(null);
    try jws.objectField("blinking");
    try jws.write(w.preview_blinking);
    try jws.objectField("drawn_face");
    try jws.write(w.preview_face[0..w.preview_face_len]);
    try jws.objectField("drawn_caption");
    try jws.write(w.preview_caption[0..w.preview_caption_len]);
    try jws.endObject();
}

/// The Font row (T3766), as its menu and its lines show it: the menu's
/// items, the not-installed warning ("subtitle"), "+N fallback" (null when
/// hidden) and its tooltip, the fallback chips, and whether the Fallback
/// fonts line is drawn ("other_visible", the GTK seam's name).
fn writeFont(jws: *std.json.Stringify, alloc: Allocator, w: *SettingsWindow) !void {
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try jws.objectField("choices");
    try jws.beginArray();
    for (try w.fontChoices(arena)) |c| {
        try jws.beginObject();
        try jws.objectField("value");
        try jws.write(c.value);
        try jws.objectField("label");
        try jws.write(c.label);
        try jws.endObject();
    }
    try jws.endArray();
    var wb: [600]u8 = undefined;
    try jws.objectField("subtitle");
    try jws.write(w.fontWarning(&wb));
    var lb: [32]u8 = undefined;
    var tb: [1024]u8 = undefined;
    const fb = w.fontFallback(&lb, &tb);
    try jws.objectField("fallback");
    try jws.write(if (fb) |x| x.label else null);
    try jws.objectField("fallback_tooltip");
    try jws.write(if (fb) |x| x.tip else null);
    // What the last paint drew beside the picker (null before a paint, or
    // with no fallback).
    try jws.objectField("fallback_painted");
    try jws.write(w.font_fallback_rect != null);
    const file_vals = w.fontFileValues();
    defer w.gpa.free(file_vals);
    try jws.objectField("fallback_chips");
    try jws.write(if (file_vals.len > 1) file_vals[1..] else &[_][]const u8{});
    try jws.objectField("other_visible");
    try jws.write(file_vals.len > 0);
}

fn writeRect(jws: *std.json.Stringify, r: anytype) !void {
    try jws.beginObject();
    try jws.objectField("x");
    try jws.write(r.x);
    try jws.objectField("y");
    try jws.write(r.y);
    try jws.objectField("w");
    try jws.write(r.w);
    try jws.objectField("h");
    try jws.write(r.h);
    try jws.endObject();
}

fn writeState(jws: *std.json.Stringify, alloc: Allocator, w_opt: ?*SettingsWindow, ok: ?bool, undo: ?SettingsModel.UndoResult) !void {
    try jws.beginObject();
    try jws.objectField("success");
    try jws.write(true);
    try jws.objectField("data");
    try jws.beginObject();
    try jws.objectField("open");
    try jws.write(w_opt != null);
    // The mode this launch runs in (T3180) - latched at startup, so a
    // write to `macos-window-mode` moves the row and not this.
    try jws.objectField("window_mode");
    try jws.write(@tagName(@import("window_mode.zig").current()));
    if (ok) |o| {
        try jws.objectField("ok");
        try jws.write(o);
    }
    if (undo) |u| {
        try jws.objectField("undo");
        try jws.write(@tagName(u));
    }
    if (w_opt) |w| {
        // How the open went (T3664): ms until the window was on screen and
        // painted, whether it got there before the theme read finished, and
        // how long that read took.
        try jws.objectField("opened");
        try jws.beginObject();
        try jws.objectField("open_ms");
        try jws.write(w.open_ms);
        try jws.objectField("before_themes");
        try jws.write(w.shown_before_themes);
        try jws.objectField("themes_ms");
        try jws.write(w.themes_ms);
        try jws.endObject();
        try jws.objectField("page");
        try jws.write(@tagName(w.page));
        try jws.objectField("filter");
        try jws.write(@tagName(w.filter));
        try jws.objectField("query");
        try jws.write(w.query());
        try jws.objectField("searching");
        try jws.write(w.searching());
        try jws.objectField("total");
        try jws.write(w.catalog.entries.len);
        try jws.objectField("matched");
        try jws.write(w.matchedCount());
        try jws.objectField("changed_in_file");
        try jws.write(w.changedInFile());
        try jws.objectField("curated_hits");
        try jws.write(w.curated_hits);
        try jws.objectField("revealed");
        try jws.write(w.revealed_key);
        // The page's scroll offset and height (T3738): the oracle for the
        // wheel, which a touchpad's small deltas used to leave at zero.
        try jws.objectField("scroll");
        try jws.write(w.scroll);
        try jws.objectField("content_h");
        try jws.write(w.content_h);
        // Appearance > Theme, as the section reads it.
        try jws.objectField("theme");
        {
            const cat = w.themeCatalog();
            const sel = w.themeSelection();
            try jws.beginObject();
            try jws.objectField("follows");
            try jws.write(if (sel) |s| s.follows_system else false);
            try jws.objectField("light");
            try jws.write(if (sel) |s| s.light else null);
            try jws.objectField("dark");
            try jws.write(if (sel) |s| s.dark else null);
            try jws.objectField("mismatch");
            try jws.write(if (sel) |s| (if (theme_catalog.mismatch(cat, s)) |m| @tagName(m) else null) else null);
            try jws.objectField("light_count");
            try jws.write(cat.count(true));
            try jws.objectField("dark_count");
            try jws.write(cat.count(false));
            // The tile grid (T2682), from the same answer the painter reads.
            const tab = w.themeTab();
            try jws.objectField("tab");
            try jws.write(@tagName(tab));
            try jws.objectField("filter");
            try jws.write(w.theme_filter.text());
            try jws.objectField("filter_focused");
            try jws.write(w.themeFilterFocused());
            try jws.objectField("show_all");
            try jws.write(w.theme_show_all);
            try jws.objectField("selected");
            try jws.write(SettingsWindow.themeGridCurrent(sel, tab));
            if (w.themeGrid(alloc)) |grid| {
                defer grid.deinit(alloc);
                try jws.objectField("kind_total");
                try jws.write(grid.kind_total);
                try jws.objectField("matched");
                try jws.write(grid.matched);
                try jws.objectField("more");
                try jws.write(grid.more);
                try jws.objectField("tiles");
                try jws.beginArray();
                for (grid.shown) |i| try jws.write(cat.themes[i].name);
                try jws.endArray();
            } else |_| {}
            // The tiles and tabs the last paint recorded (a click target).
            try jws.objectField("painted_tiles");
            try jws.beginArray();
            for (w.hits.items) |h| if (h.kind == .theme_tile) try jws.write(h.key);
            try jws.endArray();
            // Each painted tile's and tab's hover help (T2699), from the
            // function the tooltip itself shows - Mac's `.help` text.
            try jws.objectField("tile_tips");
            try jws.beginArray();
            for (w.hits.items) |h| if (h.kind == .theme_tile) {
                var tb: [512]u8 = undefined;
                try jws.write(w.hitTip(h, &tb) orelse "");
            };
            try jws.endArray();
            try jws.objectField("tab_tips");
            try jws.beginArray();
            for (w.hits.items) |h| if (h.kind == .theme_tab) {
                var tb: [128]u8 = undefined;
                try jws.write(w.hitTip(h, &tb) orelse "");
            };
            try jws.endArray();
            try jws.objectField("painted_all");
            var painted_all = false;
            for (w.hits.items) |h| painted_all = painted_all or h.kind == .theme_all;
            try jws.write(painted_all);
            // The user's own themes, with their kind (a clash shows here as
            // the user's copy).
            try jws.objectField("user_themes");
            try jws.beginArray();
            for (cat.themes) |*t| if (t.is_user) {
                try jws.beginObject();
                try jws.objectField("name");
                try jws.write(t.name);
                try jws.objectField("light");
                try jws.write(t.isLight());
                try jws.endObject();
            };
            try jws.endArray();
            try jws.endObject();
        }
        try writePreview(jws, w);
        // The window's open hover tip's words ("" when none is up), T2699.
        try jws.objectField("tip");
        try jws.write(w.shownTip());
        // The sidebar: each page and its changed count.
        try jws.objectField("pages");
        try jws.beginArray();
        for (SettingsWindow.pages) |pg| {
            try jws.beginObject();
            try jws.objectField("id");
            try jws.write(@tagName(pg.id));
            try jws.objectField("title");
            try jws.write(pg.title);
            try jws.objectField("count");
            try jws.write(w.changedOn(pg.id));
            try jws.endObject();
        }
        try jws.endArray();
        try jws.objectField("file");
        try jws.write(w.main_path);
        try jws.objectField("editing");
        try jws.write(w.editingKey());
        // The keyboard focus (T2678): where typing goes, and the control Tab
        // landed on - painted (and wholly inside the list) or not.
        try jws.objectField("focus");
        try jws.write(@tagName(w.focus));
        try jws.objectField("kb");
        if (w.kb) |t| {
            try jws.beginObject();
            try jws.objectField("kind");
            try jws.write(@tagName(t.kind));
            try jws.objectField("key");
            try jws.write(t.key());
            try jws.objectField("index");
            try jws.write(t.index);
            const painted = kb_view.focusedHit(w);
            try jws.objectField("painted");
            try jws.write(painted != null);
            try jws.objectField("in_view");
            const list = w.frame().list;
            try jws.write(if (painted) |h| h.rect.y >= list.y and h.rect.y + h.rect.h <= list.y + list.h else false);
            try jws.endObject();
        } else try jws.write(null);
        try jws.objectField("reset_shown");
        try jws.beginArray();
        for (w.hits.items) |h| if (h.kind == .reset) try jws.write(h.key);
        try jws.endArray();
        try jws.objectField("doc");
        try jws.write(w.doc_key);
        // The custom sections the form lays out, in order.
        try jws.objectField("customs");
        try jws.beginArray();
        for (w.items) |it| if (it.kind == .custom) try jws.write(@tagName(it.custom));
        try jws.endArray();
        // The section footer lines, in order (T3190).
        try jws.objectField("footers");
        try jws.beginArray();
        for (w.items) |it| if (it.kind == .footer) try jws.write(it.title);
        try jws.endArray();
        try writeAdvanced(jws, w);
        try writeLive(jws, w);
        try jws.objectField("rows");
        try jws.beginArray();
        if (w.reader()) |r| for (w.listedKeys()) |key| {
            const entry = w.catalog.get(key);
            const repeatable = if (entry) |e| e.repeatable else false;
            try jws.beginObject();
            try jws.objectField("key");
            try jws.write(key);
            try jws.objectField("value");
            try jws.write(r.value(key));
            // The live config's value, not the file's line: it only moves
            // once the reload a write triggers has applied.
            try jws.objectField("effective");
            try jws.write(if (w.effective) |*e| (if (e.get(key)) |x| x.value() else null) else null);
            try jws.objectField("modified");
            try jws.write(r.isModified(key));
            try jws.objectField("set_in_file");
            try jws.write(r.isSetInFile(key));
            try jws.objectField("repeatable");
            try jws.write(repeatable);
            const src = w.overridingSource(key);
            try jws.objectField("readonly");
            try jws.write(src != null);
            try jws.objectField("override");
            try jws.write(if (src) |s| s.path else null);
            try jws.objectField("problem");
            try jws.write(w.model.problem(key));
            // The amber note (T3905: a WSL folder on a Windows drive).
            try jws.objectField("warning");
            try jws.write(w.rowWarning(key));
            // Curated: the page that owns the key (the reveal link), and on
            // a curated page the row's label, control, shown value, and
            // whether its condition leaves it live.
            try jws.objectField("curated_page");
            try jws.write(if (settings_pages.pageFor(key)) |id| @tagName(id) else null);
            if (!w.searching() and w.page == .advanced) {} else if (settings_pages.rowFor(key)) |row| {
                try jws.objectField("label");
                try jws.write(row.label);
                try jws.objectField("hint");
                try jws.write(row.hint);
                try jws.objectField("control");
                try jws.write(@tagName(row.control));
                try jws.objectField("shown");
                try jws.write(row.labelFor(r.value(key)));
                try jws.objectField("enabled");
                try jws.write(w.rowEnabled(row));
                var dbuf: [std.fs.max_path_bytes]u8 = undefined;
                if (row.control == .font) _ = w.ensureFonts(false);
                try jws.objectField("display");
                try jws.write(w.controlDisplay(&dbuf, row));
                if (row.control == .font) try writeFont(jws, alloc, w);
                // The folder popup's items as it would show them (T3909: the
                // WSL row's are Linux ones); null labels are separators.
                if (row.control == .folder) {
                    var menu: SettingsWindow.FolderMenu = .{};
                    if (w.folderMenu(key, &menu)) {
                        try jws.objectField("menu");
                        try jws.write(menu.labels[0..menu.n]);
                        try jws.objectField("menu_checked");
                        try jws.write(menu.checked);
                    }
                }
                if (row.control == .shell_folders) try writeShellFolders(jws, alloc, w);
                if (row.control == .flags) {
                    const ctl = @import("settings_controls.zig");
                    try jws.objectField("flags");
                    try jws.beginArray();
                    for ((if (entry) |e| e.options else null) orelse &.{}) |o| {
                        try jws.beginObject();
                        try jws.objectField("name");
                        try jws.write(o);
                        try jws.objectField("on");
                        try jws.write(ctl.flagState(r.value(key), o) orelse false);
                        try jws.endObject();
                    }
                    try jws.endArray();
                }
            }
            if (repeatable) {
                const file_vals = try w.file.values(alloc, key);
                defer alloc.free(file_vals);
                try jws.objectField("file_values");
                try jws.write(file_vals);
            }
            try jws.endObject();
        };
        try jws.endArray();
    }
    try jws.endObject();
    try jws.endObject();
}

/// T3910: the per-shell folder table as it paints: "shell_folders" is its
/// rows (`spec` as the file spells it, `label` as the cell shows it, the
/// `folder`, the shell's `family`), and "shell_folder_edit" the open cell
/// (`at` null for a new row) or null.
fn writeShellFolders(jws: anytype, alloc: Allocator, w: *SettingsWindow) !void {
    const shell_folder = @import("../ipc/shell_folder.zig");
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const rows = try w.shellFolderRows(arena_state.allocator());
    try jws.objectField("shell_folders");
    try jws.beginArray();
    for (rows) |row| {
        var lb: [256]u8 = undefined;
        try jws.beginObject();
        try jws.objectField("spec");
        try jws.write(row.spec);
        try jws.objectField("label");
        try jws.write(if (row.spec.len == 0) settings_controls.shell_folder_bad_label else settings_controls.shellSpecLabel(&lb, row.spec));
        try jws.objectField("folder");
        try jws.write(row.folder);
        try jws.objectField("family");
        try jws.write(if (row.spec.len == 0) null else @tagName(shell_folder.ofSpec(row.spec).family()));
        try jws.endObject();
    }
    try jws.endArray();
    try jws.objectField("shell_folder_edit");
    if (w.shellFolderEdit()) |e| {
        try jws.beginObject();
        try jws.objectField("at");
        try jws.write(e.at());
        try jws.objectField("spec");
        try jws.write(e.spec());
        try jws.endObject();
    } else try jws.write(null);
}

const testing = std.testing;

test "ipc_settings: parse" {
    const r = try parse(&.{ "--op=set", "--key=font-size", "--value=15", "--filter=changed" });
    try testing.expectEqual(Op.set, r.op);
    try testing.expectEqualStrings("font-size", r.key.?);
    try testing.expectEqualStrings("15", r.value.?);
    try testing.expectEqual(SettingsWindow.Filter.changed, r.filter.?);
    try testing.expectError(error.MissingOp, parse(&.{"--key=x"}));
    try testing.expectError(error.BadOp, parse(&.{"--op=nope"}));
    try testing.expectError(error.BadFilter, parse(&.{ "--op=state", "--filter=some" }));
    try testing.expectEqual(SettingsWindow.Filter.uncovered, (try parse(&.{ "--op=state", "--filter=uncovered" })).filter.?);
    try testing.expectEqual(Op.choose, (try parse(&.{ "--op=choose", "--key=scrollbar", "--value=never" })).op);
    try testing.expectEqual(SettingsWindow.PageId.terminal, (try parse(&.{ "--op=state", "--page=terminal" })).page.?);
    try testing.expectError(error.BadNumber, parse(&.{ "--op=remove", "--index=-1" }));
    try testing.expectEqual(Op.show_change, (try parse(&.{"--op=show_change"})).op);
    try testing.expectEqual(@as(usize, 2), (try parse(&.{ "--op=restore", "--index=2" })).index.?);
}
