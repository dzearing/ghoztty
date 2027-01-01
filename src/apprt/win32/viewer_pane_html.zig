//! A viewer pane's local-page plane (split out of `ViewerPane.zig` by T4674): the
//! read grant a rendered `.html` file is served under, and what happens to it as
//! the pane moves.
//!
//! - **Granting** - `syncHtmlGrant` derives the grant for a file the PANE opens.
//! - **Serving** - `servePageResource` answers the page host from that grant.
//! - **Committing** - `syncCommittedPage` reconciles the pane with a page URL the
//!   browser committed, including one it walked back to. `viewer_html_history`
//!   holds the rules for what such a walk may restore.
//!
//! The functions take `self: *ViewerPane` and are aliased back into
//! `ViewerPane.zig` under its "Split modules" banner.

const std = @import("std");
const ViewerPane = @import("ViewerPane.zig");
const iface = @import("webview2_iface.zig");
const content = @import("viewer_content.zig");
const ViewerResourceServe = @import("ViewerResourceServe.zig");

const Allocator = ViewerPane.Allocator;
const log = ViewerPane.log;
const not_found_reason = ViewerPane.not_found_reason;

/// Re-derive the read grant and the page URL a rendered `.html` file loads
/// from (T601), for a navigation the PANE issued — an open, the address bar,
/// Home, a session restore. Every one of those names a file outright, so the
/// grant is re-derived from it; a navigation the PAGE issued is handled by
/// `syncCommitted`, which keeps the grant it was given.
///
/// Non-fatal throughout: a pane that cannot build a page URL falls back to the
/// template and its error card, which says which file and why, rather than
/// leaving a blank pane behind a silent failure.
pub fn syncHtmlGrant(self: *ViewerPane, alloc: Allocator) void {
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
pub fn servePageResource(
    self: *ViewerPane,
    env: *iface.ICoreWebView2Environment,
    a: *iface.ICoreWebView2WebResourceRequestedEventArgs,
    alloc: Allocator,
    req: *iface.ICoreWebView2WebResourceRequest,
    uri: []const u8,
    rel: []const u8,
) void {
    // A walk back onto this page has not committed yet (T4674): the page's own
    // requests are answered from the grant it is returning to.
    var ref_buf: [4096]u8 = undefined;
    const referer = if (self.html_history.armed != null)
        ViewerPane.requestHeader(req, std.unicode.utf8ToUtf16LeStringLiteral("Referer"), &ref_buf)
    else
        null;
    const root = self.html_history.rootFor(uri, referer) orelse self.html_root orelse {
        // No grant means no page: a request on this host with nothing behind it
        // is a stale load from a pane that has since moved on.
        self.respond(env, a, alloc, "", "text/plain", 404, not_found_reason, .no_store);
        return;
    };
    var range_buf: [256]u8 = undefined;
    const range = ViewerPane.requestRange(req, &range_buf);
    const job = ViewerResourceServe.makeJob(alloc, .page, rel, range) orelse {
        self.respond(env, a, alloc, "", "text/plain", 404, not_found_reason, .no_store);
        return;
    };
    job.addCandidate(content.candidateUnder(alloc, root, rel) catch null);
    self.serveJob(env, a, alloc, job);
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
pub fn syncCommittedPage(self: *ViewerPane, alloc: Allocator, src: []const u8) void {
    // Back or Forward onto a page this pane has shown before brings that page's
    // own grant with it (T4674), not one derived from where the walk landed.
    if (self.html_history.takeCommitted(alloc, src)) |returning| {
        if (self.html_root) |old| alloc.free(old);
        self.html_root = returning;
        log.info("viewer html pane={s} returned to page={s} root={s}", .{ self.paneId(), src, returning });
    }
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
    self.html_history.remember(alloc, src, root);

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
