//! Off-UI-thread git for one diff viewer pane (T463; Mac's `ViewerDiffLoader`,
//! which does the same job on a `DispatchQueue`).
//!
//! The spec, the argv shaping and the output parsing are `viewer_diff.zig`,
//! which is pure and asserts in the none lane. What lives here is the part that
//! has to touch the OS: spawning `git`, reading untracked files off disk,
//! keeping both OFF the message loop, and posting a completion back to the
//! pane's host window.
//!
//! **Nothing here may run on the UI thread.** A listing is three to six process
//! spawns and a patch is one more, and the win32 viewer's message loop is the
//! same one the terminal next door draws on — a `git diff` on it is a visible
//! stall in a pane that has nothing to do with the viewer.
//!
//! ## Two requests, two workers
//!
//! A pane asks for two different things — the FILE LIST (eager, but up to six
//! gits on a large repository) and ONE FILE'S PATCH (only when that file is
//! opened). Each has its own worker slot (T3114; Mac 6c854957d moved patches
//! onto their own queue for the same reason): a click on a file must not wait
//! behind a listing that a large repository takes seconds to produce. Running
//! the two side by side is safe because every `status` and `diff` this spawns
//! goes through `git_run.captureAlloc`, which sets `GIT_OPTIONAL_LOCKS=0`, so
//! neither takes the index lock (the rest are read-only `rev-parse`s).
//!
//! Within a slot there is still exactly one worker: a request arriving while
//! that slot's worker is out is remembered and re-issued from its completion,
//! which is what keeps a live-refreshing status pane from stacking spawns
//! behind a slow repository. The same rule is what makes a stale answer
//! harmless: only the newest request of each kind survives, so a fast
//! click-through of a file list never renders a file the reader has already
//! moved past.
const Probe = @This();

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const is_windows = builtin.os.tag == .windows;

const w32 = @import("win32.zig");
const diff = @import("viewer_diff.zig");
const worktree = @import("viewer_worktree.zig");
const git_run = @import("git_run.zig");
const worker_pool = @import("worker_pool.zig");

const log = std.log.scoped(.viewer_diff);

/// Retained bytes of one file-list invocation. Past this the list is truncated
/// and says so — a repository whose `--name-status` runs to 16 MB is not a diff
/// anyone is reading, and the page caps its own row count long before this.
const listing_cap = 16 * 1024 * 1024;

/// Retained bytes of one file's patch. The page stops appending rows at 20 000
/// and offers a button, so anything past this is already beyond what it draws.
const patch_cap = 8 * 1024 * 1024;

/// An untracked file bigger than this is summarized rather than read: it is new
/// content, so "the diff" would be the whole file. Mac's `untrackedByteCap`.
const untracked_byte_cap = 2 * 1024 * 1024;

/// One entry in the file list, with its strings owned by the probe.
/// `viewer_diff.File` is the same thing borrowed from git's output; this is the
/// copy that outlives it.
pub const Entry = struct {
    path: []u8,
    old_path: ?[]u8 = null,
    status: diff.Status,
    origin: diff.Origin,
    additions: u32 = 0,
    deletions: u32 = 0,
    binary: bool = false,

    pub fn view(self: *const Entry) diff.File {
        return .{
            .path = self.path,
            .old_path = self.old_path,
            .status = self.status,
            .origin = self.origin,
            .additions = self.additions,
            .deletions = self.deletions,
            .binary = self.binary,
        };
    }

    /// Same file, same side, same counts — what a live refresh compares to
    /// decide whether the page has anything to redraw.
    fn eql(self: Entry, other: Entry) bool {
        if (self.status != other.status or self.origin != other.origin) return false;
        if (self.additions != other.additions or self.deletions != other.deletions) return false;
        if (self.binary != other.binary) return false;
        if (!std.mem.eql(u8, self.path, other.path)) return false;
        const a = self.old_path orelse "";
        const b = other.old_path orelse "";
        return std.mem.eql(u8, a, b);
    }

    fn destroy(self: *Entry, alloc: Allocator) void {
        alloc.free(self.path);
        if (self.old_path) |o| alloc.free(o);
    }
};

/// Why a listing produced nothing, with its one string owned.
pub const Failure = struct {
    kind: enum { no_directory, not_a_repository, no_default_base, git_failed, git_timed_out },
    /// The directory or the revspec the message names. Owned; null for the
    /// two cases whose sentence needs no argument.
    arg: ?[]u8 = null,

    /// The pure `viewer_diff.Failure` this stands for, borrowing `arg`.
    pub fn view(self: *const Failure) diff.Failure {
        return switch (self.kind) {
            .no_directory => .no_directory,
            .not_a_repository => .{ .not_a_repository = self.arg orelse "" },
            .no_default_base => .no_default_base,
            .git_failed => .{ .git_failed = self.arg orelse "" },
            .git_timed_out => .{ .git_timed_out = self.arg orelse "" },
        };
    }

    fn destroy(self: *Failure, alloc: Allocator) void {
        if (self.arg) |a| alloc.free(a);
    }
};

/// What a completion post is about. `unchanged` is a working-tree poll whose
/// one-spawn fingerprint matched the listing already published (T3038): the
/// probe's state is untouched, and there is nothing to redraw.
pub const Completion = enum { none, listing, patch, unchanged };

/// What an untracked file's line count was computed from, so the next listing
/// can skip re-reading a file that has not changed (T3038). The count is the
/// expensive part: up to 2 MB read per file, every listing.
pub const UntrackedStat = struct {
    path: []u8,
    size: u64,
    mtime: i128,
    additions: u32,
    binary: bool,
};

fn freeUntrackedStats(alloc: Allocator, list: *std.ArrayList(UntrackedStat)) void {
    for (list.items) |u| alloc.free(u.path);
    list.deinit(alloc);
    list.* = .empty;
}

const Kind = enum { listing, patch };

/// Everything a worker owns for one request. Allocated by the requester, filled
/// by the worker, consumed and freed by the completion — so no field is ever
/// touched by two threads at once, and the thread `join` in `complete` is what
/// publishes the worker's writes.
const Job = struct {
    alloc: Allocator,
    kind: Kind,

    /// The diff location this answers, owned, so the spec can be re-parsed on
    /// the worker without sharing the pane's buffer.
    location: []u8,
    /// The pane's origin directory (listing jobs), owned.
    directory: ?[]u8 = null,
    /// The repository the patch job runs in, owned.
    repo: ?[]u8 = null,
    /// The file a patch job is for, owned.
    file: ?Entry = null,
    /// Where the page should land in that file: `first`, `last`, or null.
    scroll_to: ?[]const u8 = null,
    /// A working-tree POLL rather than an explicit ask (T3038): it may answer
    /// `unchanged` instead of re-running the listing.
    poll: bool = false,
    /// The repository root a previous listing already resolved for this
    /// directory, owned, so a poll does not spawn git to ask it again.
    known_root: ?[]u8 = null,
    /// The fingerprint of the listing the pane is showing.
    known_fingerprint: ?u64 = null,
    /// The probe's untracked-file counts, BORROWED: only `complete` and
    /// `deinit` replace that list, and both join this worker first.
    prior_untracked: []const UntrackedStat = &.{},

    // --- filled by the worker -------------------------------------------
    out_repo: ?[]u8 = null,
    /// The range a bare `git-diff:` resolved to, owned, so the pane's spec
    /// stops being `.branch` once git has answered.
    out_range: ?[]u8 = null,
    out_files: std.ArrayList(Entry) = .empty,
    out_failure: ?Failure = null,
    out_patch: ?[]u8 = null,
    out_fingerprint: ?u64 = null,
    out_unchanged: bool = false,
    /// git processes this job launched, for `git_processes`.
    out_git: u64 = 0,
    /// Set by the pane's teardown so the join does not wait out a slow git
    /// (T3045). Lives in the job because the job outlives nothing the worker
    /// touches, and is freed only after that join.
    cancel: git_run.Cancel = .{},
    out_untracked: std.ArrayList(UntrackedStat) = .empty,
    /// Set by the worker, last, once every `out_` field above is written
    /// (T3114). With two slots a completion post no longer says WHICH worker
    /// landed, so `complete` joins only a slot whose job reads done - joining
    /// the other would block the GUI thread on a git still running.
    done: std.atomic.Value(bool) = .init(false),

    fn destroy(self: *Job) void {
        const alloc = self.alloc;
        alloc.free(self.location);
        if (self.directory) |d| alloc.free(d);
        if (self.repo) |r| alloc.free(r);
        if (self.file) |*f| f.destroy(alloc);
        if (self.out_repo) |r| alloc.free(r);
        if (self.out_range) |r| alloc.free(r);
        for (self.out_files.items) |*f| f.destroy(alloc);
        self.out_files.deinit(alloc);
        if (self.out_failure) |*f| f.destroy(alloc);
        if (self.out_patch) |p| alloc.free(p);
        if (self.known_root) |r| alloc.free(r);
        freeUntrackedStats(alloc, &self.out_untracked);
        alloc.destroy(self);
    }
};

/// One worker and the job it is answering (T3114).
const Slot = struct {
    thread: ?worker_pool.Thread = null,
    job: ?*Job = null,
    /// When the current worker was spawned, for "out for how long".
    spawned_at_ms: i64 = 0,

    fn busy(self: *const Slot) bool {
        return self.thread != null;
    }

    /// A job whose answer `complete` may take without blocking: its worker
    /// has finished writing it, or there never was a worker (unit tests).
    fn finished(self: *const Slot) bool {
        const job = self.job orelse return false;
        return self.thread == null or job.done.load(.acquire);
    }

    /// Stop the git in flight, wait for the worker, drop the job.
    fn shutdown(self: *Slot) void {
        if (self.thread) |t| {
            // Stop the git in flight first (T3045): a listing is up to six
            // gits in a row, 15 s deadline each, and this join runs on the GUI
            // thread.
            if (self.job) |j| j.cancel.request();
            t.join();
            self.thread = null;
        }
        if (self.job) |j| {
            j.destroy();
            self.job = null;
        }
    }
};

alloc: Allocator,

/// Where a completion is posted. Null until the pane has a host window, which
/// is also every unit test — such a probe runs nothing.
hwnd: if (is_windows) ?w32.HWND else void = if (is_windows) null else {},
message: u32 = 0,
/// The other way to be told (the Linux viewer, T3417): called ON THE WORKER
/// THREAD once a job's answer is ready, so it must only hand off to the UI
/// loop (GTK: `g_idle_add`) - `complete` still runs on the UI thread, as on
/// Windows.
notify: ?Notify = null,

// --- published state, read by the pane on the GUI thread ------------------

/// The repository the current listing came from. Owned.
repo: ?[]u8 = null,
/// The resolved range a `.branch` spec stands for. Owned.
range: ?[]u8 = null,
/// The current file list. Owned.
files: std.ArrayList(Entry) = .empty,
/// Why there is no listing. Owned.
failure: ?Failure = null,
/// The patch the last patch job produced, and which file it belongs to.
/// Owned; null when that file is binary or git had nothing to say.
patch: ?[]u8 = null,
patch_path: ?[]u8 = null,
/// Where the page should land in that patch's file (`first` / `last` / null),
/// as the request that produced it asked (T3535). Published with the patch so
/// a deferred request's scroll cannot be paired with another job's file.
/// Borrowed: callers pass static literals.
patch_scroll: ?[]const u8 = null,

/// The directory `repo` was resolved FROM (T3038). A poll from the same
/// directory reuses `repo` instead of spawning git to find it again. Owned.
repo_dir: ?[]u8 = null,
/// The working tree's fingerprint as of the current listing; null when the
/// listing is not a working tree, or git could not say (T3038).
fingerprint: ?u64 = null,
/// Untracked files' line counts and what they were counted from (T3038). Owned.
untracked_stats: std.ArrayList(UntrackedStat) = .empty,

// --- request bookkeeping --------------------------------------------------

/// The file list's worker. Polls are dropped only while THIS is out.
listing_slot: Slot = .{},
/// One file's patch's worker, so a click never queues behind a listing.
patch_slot: Slot = .{},
/// A listing was asked for while the listing worker was out.
want_listing: bool = false,
/// A patch was asked for while the patch worker was out: the file's path,
/// owned. A path rather than an index into `files`, because a listing may
/// replace `files` before this is re-issued.
want_patch: ?[]u8 = null,
want_scroll: ?[]const u8 = null,

// --- activity counters, for the one moment they matter --------------------
//
// A probe that reads `busy` forever is three different defects — a worker still
// out, a completion that was never delivered, and a chain of re-issues that
// never leaves an idle moment — and the published state above cannot tell them
// apart (T1654). These can: `spawns` against `completions` says whether a
// worker is still out, and `deferred` says whether something keeps queueing
// behind it.
spawns: u64 = 0,
completions: u64 = 0,
deferred: u64 = 0,
/// git PROCESSES every job so far launched, and how many polls stopped at the
/// fingerprint (T3038): the pair the acceptance divides to prove an idle
/// `git-status:` pane costs one process per tick.
git_processes: u64 = 0,
unchanged_polls: u64 = 0,
/// Whether the last `.listing` completion published a file list that differs
/// from the one it replaced: what a live refresh asks before redrawing, so a
/// `git-status:` pane polling every two seconds does not re-render (and
/// re-scroll) a diff nobody changed. Decided inside `complete`, while both
/// lists are still in hand, rather than by the pane deep-copying the old list
/// before every completion (T3048).
listing_changed: bool = false,

pub fn init(alloc: Allocator) Probe {
    return .{ .alloc = alloc };
}

/// Join any worker and drop everything. Safe from any state.
///
/// The join is not optional: the worker writes into a `Job` this then frees,
/// and a pane can be closed while git is still starting up.
pub fn deinit(self: *Probe) void {
    // Ask both workers to stop before waiting on either, so a closing pane
    // waits out at most one cancellation, not two in a row.
    if (self.listing_slot.job) |j| j.cancel.request();
    if (self.patch_slot.job) |j| j.cancel.request();
    self.listing_slot.shutdown();
    self.patch_slot.shutdown();
    self.clearWantPatch();
    self.clearListing();
    self.clearPatch();
    freeUntrackedStats(self.alloc, &self.untracked_stats);
}

/// Where completions are posted. Called once the pane has a host window.
pub fn attach(self: *Probe, hwnd: w32.HWND, message: u32) void {
    self.hwnd = hwnd;
    self.message = message;
}

/// A completion callback in place of a window (T3417). See `notify`.
pub const Notify = struct {
    ctx: *anyopaque,
    func: *const fn (ctx: *anyopaque) void,
};

pub fn attachNotify(self: *Probe, n: Notify) void {
    self.notify = n;
}

/// Something will collect a worker's answer. Without it a worker is a spawn
/// nobody asked for, so none is started.
fn canComplete(self: *const Probe) bool {
    if (self.notify != null) return true;
    if (comptime is_windows) return self.hwnd != null;
    return false;
}

fn clearListing(self: *Probe) void {
    if (self.repo) |r| self.alloc.free(r);
    if (self.range) |r| self.alloc.free(r);
    self.repo = null;
    self.range = null;
    // The whole list goes, backing array included — a completion REPLACES
    // `files` with the worker's own list, so keeping this one's capacity would
    // leak the array it is stored in on every refresh (measured: a
    // `git-status:` pane polls every two seconds).
    for (self.files.items) |*f| f.destroy(self.alloc);
    self.files.deinit(self.alloc);
    self.files = .empty;
    if (self.failure) |*f| f.destroy(self.alloc);
    self.failure = null;
    if (self.repo_dir) |d| self.alloc.free(d);
    self.repo_dir = null;
    self.fingerprint = null;
}

/// Drop the patch's bytes once the page has them, keeping `patch_path` (which
/// file the last patch was for). The pane is the patch's only reader, so the
/// bytes have no use after the push (T3039).
pub fn releasePatchBytes(self: *Probe) void {
    if (self.patch) |p| self.alloc.free(p);
    self.patch = null;
}

fn clearWantPatch(self: *Probe) void {
    if (self.want_patch) |p| self.alloc.free(p);
    self.want_patch = null;
    self.want_scroll = null;
}

fn clearPatch(self: *Probe) void {
    if (self.patch) |p| self.alloc.free(p);
    if (self.patch_path) |p| self.alloc.free(p);
    self.patch = null;
    self.patch_path = null;
    self.patch_scroll = null;
}

/// The spec this probe last resolved a listing for, including the range a bare
/// `git-diff:` turned out to mean. Borrows from the probe.
pub fn resolvedSpec(self: *const Probe, location: []const u8) ?diff.Spec {
    const spec = diff.parse(location) orelse return null;
    if (spec.kind == .branch) {
        const range = self.range orelse return spec;
        return .{ .kind = .{ .range = range } };
    }
    return spec;
}

/// What a request asked for while a worker is out should do (T1654).
pub const Disposition = enum {
    /// No worker is out: run it now.
    start,
    /// Re-issue it the moment the current worker lands.
    queue,
    /// Throw it away; the worker already out is answering the same question.
    drop,
};

/// Why a listing was asked for, which is the whole of what decides the above.
pub const Reason = enum {
    /// A page that has no answer yet: a fresh navigation, a reloaded template.
    /// Losing it leaves the pane blank, so it waits its turn.
    explicit,
    /// The two-second working-tree tick. Losing it costs one interval.
    poll,
};

/// The rule, spelled out as a pure function so it can be asserted without a
/// window, a thread, or git: a poll that lands on a busy probe is DROPPED, and
/// everything else queues. Queueing a poll is what chains git end to end on a
/// repository whose listing outlasts the interval.
pub fn disposition(busy_now: bool, reason: Reason) Disposition {
    if (!busy_now) return .start;
    return switch (reason) {
        .explicit => .queue,
        .poll => .drop,
    };
}

/// Re-run the file list for a pane at `location`, opened from `directory`.
///
/// Deferring: a listing asked for while a worker is out is re-issued the moment
/// that worker lands, because the caller asked for an answer that does not
/// exist yet (a fresh page, a navigation) and dropping the request would leave
/// the pane showing nothing.
pub fn requestListing(self: *Probe, location: []const u8, directory: ?[]const u8) void {
    switch (disposition(self.listing_slot.busy(), .explicit)) {
        .start => self.startListing(location, directory, false),
        .queue => {
            self.want_listing = true;
            self.deferred += 1;
        },
        .drop => {},
    }
}

/// The two-second working-tree POLL, which must not queue (T1654).
///
/// The poll asks "is the tree still what you last told me", and a worker that
/// is already out is on its way to answering exactly that — so a tick that
/// lands while one is running has nothing to add and is DROPPED, not deferred.
/// Deferring it re-spawns git the instant the previous listing lands, and on a
/// repository whose listing takes longer than the interval that is an unbroken
/// chain: git runs continuously for as long as the pane is open, the probe
/// never reads idle for a single message-loop turn, and a `git-status:` pane on
/// a large repository costs a core for nothing. It is also what wedged the host
/// floor test, whose wait requires the probe to be idle once.
///
/// What a dropped tick costs is at most one interval of latency: the next tick
/// finds the probe free and asks again.
///
/// And a tick that DOES run asks the cheap question first (T3038): one
/// `git status` fingerprint against the one the current listing was built
/// with, and the full five-spawn listing only when it moved. An idle pane is
/// one git process per tick instead of six.
pub fn pollListing(self: *Probe, location: []const u8, directory: ?[]const u8) void {
    switch (disposition(self.listing_slot.busy(), .poll)) {
        .start => self.startListing(location, directory, true),
        .queue, .drop => {},
    }
}

/// Fetch one file's patch. `index` is into `files`, which only the GUI thread
/// mutates, so it cannot move under a caller between these two calls.
///
/// A listing in flight does NOT hold this up (T3114): the patch runs on its
/// own worker against the file list on screen. Only another patch does, and
/// then the newest ask replaces any older one still waiting.
pub fn requestPatch(self: *Probe, location: []const u8, index: usize, scroll_to: ?[]const u8) void {
    if (index >= self.files.items.len) return;
    if (self.patch_slot.busy()) {
        const path = self.alloc.dupe(u8, self.files.items[index].path) catch return;
        self.clearWantPatch();
        self.want_patch = path;
        self.want_scroll = scroll_to;
        self.deferred += 1;
        return;
    }
    self.startPatch(location, index, scroll_to);
}

fn startListing(self: *Probe, location: []const u8, directory: ?[]const u8, poll: bool) void {
    // No window is no completion, and a worker whose answer nothing can collect
    // is a process spawn nobody asked for. This is also every unit test.
    if (!self.canComplete()) return;
    const job = self.alloc.create(Job) catch return;
    job.* = .{
        .alloc = self.alloc,
        .kind = .listing,
        .location = self.alloc.dupe(u8, location) catch {
            self.alloc.destroy(job);
            return;
        },
    };
    if (directory) |d| {
        job.directory = self.alloc.dupe(u8, d) catch null;
    }
    job.prior_untracked = self.untracked_stats.items;
    if (poll) {
        job.poll = true;
        job.known_fingerprint = self.fingerprint;
        job.known_root = self.reusableRoot(directory);
    }
    self.spawn(job);
}

/// The root the current listing resolved, owned by the caller, when it was
/// resolved from `directory` and the listing did not fail; else null, and the
/// worker asks git.
fn reusableRoot(self: *const Probe, directory: ?[]const u8) ?[]u8 {
    if (self.failure != null) return null;
    const repo = self.repo orelse return null;
    const from = self.repo_dir orelse return null;
    const dir = directory orelse return null;
    if (!std.mem.eql(u8, from, dir)) return null;
    return self.alloc.dupe(u8, repo) catch null;
}

fn startPatch(self: *Probe, location: []const u8, index: usize, scroll_to: ?[]const u8) void {
    if (!self.canComplete()) return;
    const repo = self.repo orelse return;
    const entry = self.files.items[index];
    const job = self.alloc.create(Job) catch return;
    job.* = .{
        .alloc = self.alloc,
        .kind = .patch,
        .location = self.alloc.dupe(u8, location) catch {
            self.alloc.destroy(job);
            return;
        },
        .scroll_to = scroll_to,
    };
    job.repo = self.alloc.dupe(u8, repo) catch null;
    const path = self.alloc.dupe(u8, entry.path) catch {
        job.destroy();
        return;
    };
    job.file = .{
        .path = path,
        .old_path = if (entry.old_path) |o| (self.alloc.dupe(u8, o) catch null) else null,
        .status = entry.status,
        .origin = entry.origin,
        .additions = entry.additions,
        .deletions = entry.deletions,
        .binary = entry.binary,
    };
    // A `.branch` spec has already been resolved by the listing that produced
    // this file; carry that answer over so the patch runs the same range.
    if (self.range) |r| job.out_range = self.alloc.dupe(u8, r) catch null;
    self.spawn(job);
}

fn slotFor(self: *Probe, kind: Kind) *Slot {
    return switch (kind) {
        .listing => &self.listing_slot,
        .patch => &self.patch_slot,
    };
}

fn spawn(self: *Probe, job: *Job) void {
    const slot = self.slotFor(job.kind);
    std.debug.assert(!slot.busy());
    slot.job = job;
    self.spawns += 1;
    slot.spawned_at_ms = std.time.milliTimestamp();
    slot.thread = worker_pool.spawn(work, .{ self, job }) catch |err| {
        log.warn("diff worker thread failed err={}; pane will not render", .{err});
        job.destroy();
        slot.job = null;
        return;
    };
}

/// The completion post landed on the GUI thread: take the worker's answer and
/// say what it was about, so the pane knows which page call to make.
///
/// Each worker posts once, so each post takes ONE finished job (T3114). When
/// both have landed, the listing goes first and the second post takes the
/// patch; a slot whose worker is still running is never joined here.
pub fn complete(self: *Probe) Completion {
    const slot: *Slot = if (self.listing_slot.finished())
        &self.listing_slot
    else if (self.patch_slot.finished())
        &self.patch_slot
    else
        return .none;
    if (slot.thread) |t| {
        t.join();
        slot.thread = null;
        self.completions += 1;
    }
    var what: Completion = .none;
    if (slot.job) |job| {
        slot.job = null;
        self.git_processes += job.out_git;
        switch (job.kind) {
            .listing => if (job.out_unchanged) {
                self.unchanged_polls += 1;
                what = .unchanged;
            } else {
                self.listing_changed = !sameListing(self.files.items, job.out_files.items);
                self.clearListing();
                self.repo = job.out_repo;
                job.out_repo = null;
                self.range = job.out_range;
                job.out_range = null;
                self.failure = job.out_failure;
                job.out_failure = null;
                // The entries move wholesale; the job's list is emptied so its
                // destructor does not free strings this now owns.
                self.files = job.out_files;
                job.out_files = .empty;
                if (self.repo != null) {
                    self.repo_dir = job.directory;
                    job.directory = null;
                }
                self.fingerprint = job.out_fingerprint;
                // Only a listing that walked the untracked files replaces
                // their counts; a range has none to offer.
                if (job.out_fingerprint != null or job.out_untracked.items.len > 0) {
                    freeUntrackedStats(self.alloc, &self.untracked_stats);
                    self.untracked_stats = job.out_untracked;
                    job.out_untracked = .empty;
                }
                what = .listing;
            },
            .patch => {
                self.clearPatch();
                self.patch = job.out_patch;
                job.out_patch = null;
                if (job.file) |f| self.patch_path = self.alloc.dupe(u8, f.path) catch null;
                self.patch_scroll = job.scroll_to;
                what = .patch;
            },
        }
        job.destroy();
    }
    return what;
}

/// A request that arrived while the worker was out, re-issued. Called by the
/// pane AFTER it has consumed the completion, so a deferred patch is fetched
/// against the file list this completion just published.
pub fn drainDeferred(self: *Probe, location: []const u8, directory: ?[]const u8) void {
    if (self.want_listing and !self.listing_slot.busy()) {
        self.want_listing = false;
        self.startListing(location, directory, false);
    }
    if (self.want_patch) |path| if (!self.patch_slot.busy()) {
        const scroll = self.want_scroll;
        self.want_patch = null;
        self.want_scroll = null;
        defer self.alloc.free(path);
        // By path: a listing that landed meanwhile may have moved the file, or
        // dropped it, in which case there is nothing left to fetch.
        if (self.indexOf(path)) |index| self.startPatch(location, index, scroll);
    };
}

fn indexOf(self: *const Probe, path: []const u8) ?usize {
    for (self.files.items, 0..) |entry, i| {
        if (std.mem.eql(u8, entry.path, path)) return i;
    }
    return null;
}

/// True while the answer to something is still coming.
pub fn busy(self: *const Probe) bool {
    return self.listing_slot.busy() or self.patch_slot.busy();
}

/// How long the longest-running worker has been out, in ms; 0 when none is.
pub fn busyForMs(self: *const Probe) i64 {
    const now = std.time.milliTimestamp();
    var longest: i64 = 0;
    for ([_]*const Slot{ &self.listing_slot, &self.patch_slot }) |slot| {
        if (slot.busy()) longest = @max(longest, now - slot.spawned_at_ms);
    }
    return longest;
}

/// Same files, same order, same counts: the compare `complete` makes between
/// the list on screen and the one replacing it. No allocation.
fn sameListing(a: []const Entry, b: []const Entry) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| {
        if (!x.eql(y)) return false;
    }
    return true;
}

// -------------------------------------------------------------------------
// The worker
// -------------------------------------------------------------------------

fn work(self: *Probe, job: *Job) void {
    const before = git_run.spawned_on_thread;
    git_run.cancel_on_thread = &job.cancel;
    switch (job.kind) {
        .listing => workListing(job),
        .patch => workPatch(job),
    }
    // Pooled thread: the next job on it is somebody else's.
    git_run.cancel_on_thread = null;
    job.out_git = git_run.spawned_on_thread - before;
    // Last write to the job: from here `complete` may take it (T3114).
    job.done.store(true, .release);
    // A cancelled job's pane is being torn down; nobody will read this post.
    if (job.cancel.isRequested()) return;
    if (self.notify) |n| return n.func(n.ctx);
    if (comptime is_windows) if (self.hwnd) |h| {
        if (w32.PostMessageW(h, self.message, 0, 0) == 0) {
            log.debug("diff completion could not be posted", .{});
        }
    };
}

fn workListing(job: *Job) void {
    const alloc = job.alloc;
    const spec = diff.parse(job.location) orelse {
        job.out_failure = .{ .kind = .git_failed, .arg = alloc.dupe(u8, job.location) catch null };
        return;
    };

    const dir = job.directory orelse {
        job.out_failure = .{ .kind = .no_directory };
        return;
    };
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    // A poll reuses the root the pane's listing already resolved from this
    // directory (T3038); anything else asks git.
    var repo: []const u8 = job.known_root orelse
        repositoryRoot(alloc, dir, &root_buf) orelse {
        job.out_failure = .{ .kind = .not_a_repository, .arg = alloc.dupe(u8, dir) catch null };
        return;
    };

    // The working tree's one-spawn fingerprint, BEFORE the listing: a change
    // that lands between the two then reads as "moved" on the next tick, which
    // is the safe direction. A poll whose fingerprint matches the listing on
    // screen stops here, and that is the whole idle cost of a status pane.
    if (spec.tracksWorkingTree()) {
        var fp = workingTreeFingerprint(alloc, repo);
        if (fp == null and job.known_root != null) {
            // The remembered root no longer answers (moved, deleted): ask
            // git where the repository is now, as an explicit listing would.
            repo = repositoryRoot(alloc, dir, &root_buf) orelse {
                job.out_failure = .{ .kind = .not_a_repository, .arg = alloc.dupe(u8, dir) catch null };
                return;
            };
            fp = workingTreeFingerprint(alloc, repo);
        }
        job.out_fingerprint = fp;
        const same = if (fp) |now| (if (job.known_fingerprint) |was| was == now else false) else false;
        if (job.poll and same) {
            job.out_unchanged = true;
            return;
        }
    }
    job.out_repo = alloc.dupe(u8, repo) catch return;

    // A bare `git-diff:` names no base; ask git for one before anything else,
    // and say so rather than diffing against a ref that does not exist.
    var range_buf: [512]u8 = undefined;
    var resolved = spec;
    if (spec.kind == .branch) {
        const base = defaultBase(alloc, repo) orelse {
            job.out_failure = .{ .kind = .no_default_base };
            return;
        };
        defer alloc.free(base);
        resolved = spec.resolved(&range_buf, base);
        if (resolved.kind == .range) {
            job.out_range = alloc.dupe(u8, resolved.kind.range) catch null;
        }
    }

    var any_succeeded = false;
    var timed_out = false;
    for (diff.origins(resolved)) |origin| {
        const name_status = diff.nameStatusArgv(resolved, origin, git_binary, repo) orelse continue;
        const listed = git_run.captureAlloc(alloc, name_status.slice(), listing_cap) orelse continue;
        defer alloc.free(listed.bytes);
        // A non-zero exit is git REFUSING, not an empty diff — a bad revspec
        // prints nothing and fails, and rendering that as "no changes" is the
        // swallowed error this whole path exists to report.
        if (listed.timed_out) timed_out = true;
        if (!listed.ok) continue;
        any_succeeded = true;

        if (origin == .untracked) {
            appendUntracked(job, repo, listed.bytes);
            continue;
        }

        var counts_bytes: ?[]u8 = null;
        defer if (counts_bytes) |c| alloc.free(c);
        if (diff.numstatArgv(resolved, origin, git_binary, repo)) |numstat| {
            if (git_run.captureAlloc(alloc, numstat.slice(), listing_cap)) |counts| {
                if (counts.ok) counts_bytes = counts.bytes else alloc.free(counts.bytes);
            }
        }
        // Keyed once, so the join below is one lookup per file (T3048).
        var count_index: diff.CountIndex = if (counts_bytes) |c| diff.CountIndex.build(alloc, c) else .{};
        defer count_index.deinit(alloc);

        var it = diff.nameStatus(listed.bytes);
        while (it.next()) |entry| {
            var e: Entry = .{
                .path = alloc.dupe(u8, entry.path) catch continue,
                .old_path = if (entry.old_path) |o| (alloc.dupe(u8, o) catch null) else null,
                .status = entry.status,
                .origin = origin,
            };
            if (count_index.get(entry.path)) |lc| {
                e.additions = lc.additions;
                e.deletions = lc.deletions;
                e.binary = lc.binary;
            }
            job.out_files.append(alloc, e) catch {
                e.destroy(alloc);
                break;
            };
        }
    }

    if (!any_succeeded) {
        var loc_buf: [256]u8 = undefined;
        const named = resolved.canonicalLocation(&loc_buf) orelse job.location;
        job.out_failure = .{
            // A git we gave up on is not a git that refused, and the card says
            // so — "check the revision names" is useless advice for a machine
            // that stopped answering (T818).
            .kind = if (timed_out) .git_timed_out else .git_failed,
            .arg = alloc.dupe(u8, named) catch null,
        };
        if (job.out_repo) |r| {
            alloc.free(r);
            job.out_repo = null;
        }
    }
}

/// One untracked file's entry. Every line is an addition, so the count is the
/// file's own line count — cheap to read, and capped so a stray gigabyte in the
/// working tree cannot stall the list.
///
/// A file whose size and mtime match what its count was last taken from keeps
/// that count without being read again (T3038).
fn appendUntracked(job: *Job, repo: []const u8, listed: []const u8) void {
    const alloc = job.alloc;
    var prior: std.StringHashMapUnmanaged(UntrackedStat) = .empty;
    defer prior.deinit(alloc);
    for (job.prior_untracked) |u| prior.put(alloc, u.path, u) catch break;

    var it = diff.fields(listed);
    while (it.next()) |path| {
        if (path.len == 0) continue;
        var e: Entry = .{
            .path = alloc.dupe(u8, path) catch continue,
            .status = .added,
            .origin = .untracked,
            // Anything unreadable is shown as a stub, which is also the honest
            // answer for a file too big to count.
            .binary = true,
        };
        const stat = statUntracked(alloc, repo, path);
        const kept: ?UntrackedStat = blk: {
            const st = stat orelse break :blk null;
            const was = prior.get(path) orelse break :blk null;
            if (was.size != st.size or was.mtime != st.mtime) break :blk null;
            break :blk was;
        };
        if (kept) |was| {
            e.additions = was.additions;
            e.binary = was.binary;
        } else if (readUntracked(alloc, repo, path)) |bytes| {
            defer alloc.free(bytes);
            const head = bytes[0..@min(bytes.len, 8000)];
            if (std.mem.indexOfScalar(u8, head, 0) == null) {
                e.binary = false;
                var lines: u32 = 0;
                for (bytes) |c| {
                    if (c == '\n') lines += 1;
                }
                // A last line with no trailing newline still counts.
                if (bytes.len > 0 and bytes[bytes.len - 1] != '\n') lines += 1;
                e.additions = lines;
            }
        }
        if (stat) |st| rememberUntracked(job, path, st, e);
        job.out_files.append(alloc, e) catch {
            e.destroy(alloc);
            break;
        };
    }
}

fn statUntracked(alloc: Allocator, repo: []const u8, path: []const u8) ?std.fs.File.Stat {
    const joined = std.fs.path.join(alloc, &.{ repo, path }) catch return null;
    defer alloc.free(joined);
    return std.fs.cwd().statFile(joined) catch null;
}

fn rememberUntracked(job: *Job, path: []const u8, st: std.fs.File.Stat, e: Entry) void {
    const alloc = job.alloc;
    const owned = alloc.dupe(u8, path) catch return;
    job.out_untracked.append(alloc, .{
        .path = owned,
        .size = st.size,
        .mtime = st.mtime,
        .additions = e.additions,
        .binary = e.binary,
    }) catch alloc.free(owned);
}

/// One number for "the working tree as git sees it", or null when git could not
/// say (T3038). `git status --porcelain=v2` names every changed path with its
/// HEAD and index shas; each named path's size and mtime are folded in on top,
/// because a further edit to an already-modified file changes neither sha and
/// would otherwise read as "nothing moved". BLOCKING: worker thread only.
fn workingTreeFingerprint(alloc: Allocator, repo: []const u8) ?u64 {
    const argv = diff.statusFingerprintArgv(git_binary, repo);
    const out = git_run.captureAlloc(alloc, argv.slice(), listing_cap) orelse return null;
    defer alloc.free(out.bytes);
    if (!out.ok) return null;
    var h = std.hash.Wyhash.init(0);
    h.update(out.bytes);
    var dir = std.fs.cwd().openDir(repo, .{}) catch return null;
    defer dir.close();
    var it = diff.porcelainPaths(out.bytes);
    while (it.next()) |path| {
        const st = dir.statFile(path) catch {
            h.update("\x00gone");
            continue;
        };
        h.update(std.mem.asBytes(&st.size));
        h.update(std.mem.asBytes(&st.mtime));
    }
    return h.final();
}

fn readUntracked(alloc: Allocator, repo: []const u8, path: []const u8) ?[]u8 {
    const joined = std.fs.path.join(alloc, &.{ repo, path }) catch return null;
    defer alloc.free(joined);
    return std.fs.cwd().readFileAlloc(alloc, joined, untracked_byte_cap) catch null;
}

fn workPatch(job: *Job) void {
    const alloc = job.alloc;
    const file = job.file orelse return;
    const repo = job.repo orelse return;
    const parsed = diff.parse(job.location) orelse return;
    const spec: diff.Spec = if (job.out_range) |r| .{ .kind = .{ .range = r } } else parsed;

    // An untracked file has no other side for git to diff against, so its patch
    // is synthesized as an all-added file — the page then treats it exactly like
    // any other addition instead of needing a second code path.
    if (file.origin == .untracked) {
        job.out_patch = syntheticAddPatch(alloc, repo, file);
        return;
    }
    const argv = diff.patchArgv(spec, file.view(), git_binary, repo) orelse return;
    const out = git_run.captureAlloc(alloc, argv.slice(), patch_cap) orelse return;
    if (!out.ok) {
        alloc.free(out.bytes);
        return;
    }
    job.out_patch = out.bytes;
}

fn syntheticAddPatch(alloc: Allocator, repo: []const u8, file: Entry) ?[]u8 {
    if (file.binary) return null;
    const bytes = readUntracked(alloc, repo, file.path) orelse return null;
    defer alloc.free(bytes);

    var text = bytes;
    const ends_with_newline = text.len > 0 and text[text.len - 1] == '\n';
    if (ends_with_newline) text = text[0 .. text.len - 1];

    var lines: usize = if (text.len == 0) 0 else 1;
    for (text) |c| {
        if (c == '\n') lines += 1;
    }

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    out.print(alloc,
        \\diff --git a/{s} b/{s}
        \\new file mode 100644
        \\--- /dev/null
        \\+++ b/{s}
        \\@@ -0,0 +1,{d} @@
        \\
    , .{ file.path, file.path, file.path, lines }) catch return null;

    var it = std.mem.splitScalar(u8, text, '\n');
    var first = true;
    while (it.next()) |line| {
        if (text.len == 0 and first) break;
        out.append(alloc, '+') catch return null;
        // The line's bytes as they are on disk, a CR included: that is what git
        // itself would emit for a CRLF file, and the page renders both alike.
        out.appendSlice(alloc, line) catch return null;
        out.append(alloc, '\n') catch return null;
        first = false;
    }
    if (!ends_with_newline and text.len > 0) {
        out.appendSlice(alloc, "\\ No newline at end of file\n") catch return null;
    }
    return out.toOwnedSlice(alloc) catch null;
}

// -------------------------------------------------------------------------
// git
// -------------------------------------------------------------------------

/// The binary every invocation here names. A diff pane runs several commands
/// per refresh, so the PATH walk `viewer_worktree` does for the root query is
/// paid once, there, and everything after it uses the plain name — which is
/// what actually ran when the root query succeeded.
const git_binary = worktree.git_paths[0];

/// The top-level directory of the working tree containing `dir`, into `buf`;
/// null when it is not in one. BLOCKING — worker thread only.
fn repositoryRoot(alloc: Allocator, dir: []const u8, buf: []u8) ?[]const u8 {
    if (!worktree.realDirExists(dir)) return null;
    for (worktree.git_paths, 0..) |_, i| {
        const argv = worktree.rootArgv(i, dir);
        var out_buf: [std.fs.max_path_bytes + 64]u8 = undefined;
        const out = git_run.capture(alloc, &argv, &out_buf) orelse continue;
        // A Linux host's root keeps its slashes (T3417).
        return if (comptime is_windows) worktree.parseRoot(buf, out) else worktree.parseRootPosix(buf, out);
    }
    return null;
}

/// The base a bare `git-diff:` compares the current branch against, owned by
/// the caller. Ordered by what a human means by "the mainline": the remote's
/// declared default branch, then the usual names. Null in a repo with none of
/// them, so the caller can SAY so.
fn defaultBase(alloc: Allocator, repo: []const u8) ?[]u8 {
    var buf: [1024]u8 = undefined;
    {
        const argv = diff.symbolicRefArgv(git_binary, repo);
        if (git_run.capture(alloc, argv.slice(), &buf)) |out| {
            if (diff.parseSymbolicRef(out)) |ref| return alloc.dupe(u8, ref) catch null;
        }
    }
    for (diff.default_base_candidates) |candidate| {
        const argv = diff.verifyRefArgv(git_binary, repo, candidate);
        const out = git_run.captureAlloc(alloc, argv.slice(), 1024) orelse continue;
        defer alloc.free(out.bytes);
        // `--verify --quiet` prints the sha and exits 0 only when the ref
        // exists; an unknown ref is a silent non-zero, which is the answer.
        if (out.ok and std.mem.trim(u8, out.bytes, " \t\r\n").len > 0) {
            return alloc.dupe(u8, candidate) catch null;
        }
    }
    return null;
}

// -------------------------------------------------------------------------
// Tests
// -------------------------------------------------------------------------

const testing = std.testing;

test "a probe with no window resolves nothing and frees cleanly" {
    var p = Probe.init(testing.allocator);
    defer p.deinit();
    p.requestListing("git-status:", "D:\\git\\ghoztty");
    try testing.expect(!p.busy());
    try testing.expectEqual(Completion.none, p.complete());
}

test "T3048: a listing compares equal only on the same files, order and counts" {
    const a: Entry = .{ .path = @constCast("a.zig"), .status = .modified, .origin = .unstaged, .additions = 1 };
    const b: Entry = .{ .path = @constCast("b.zig"), .status = .added, .origin = .unstaged, .additions = 2 };
    var a_more = a;
    a_more.additions = 3;
    try testing.expect(sameListing(&.{}, &.{}));
    try testing.expect(sameListing(&.{ a, b }, &.{ a, b }));
    try testing.expect(!sameListing(&.{ a, b }, &.{ b, a }));
    try testing.expect(!sameListing(&.{a}, &.{ a, b }));
    try testing.expect(!sameListing(&.{ a, b }, &.{ a_more, b }));
}

test "the file list of this repository's own working tree" {
    if (!worktree.realDirExists("D:\\git\\ghoztty")) return error.SkipZigTest;
    var p = Probe.init(testing.allocator);
    defer p.deinit();
    // No window: drive the worker directly, which is what `work` does minus the
    // post. That is the whole impure surface worth asserting here.
    const job = try testing.allocator.create(Job);
    job.* = .{
        .alloc = testing.allocator,
        .kind = .listing,
        .location = try testing.allocator.dupe(u8, "git-status:"),
        .directory = try testing.allocator.dupe(u8, "D:\\git\\ghoztty\\src"),
    };
    defer job.destroy();
    workListing(job);

    // The repo root is the checkout, not the subdirectory it was asked about.
    try testing.expect(job.out_failure == null);
    try testing.expectEqualStrings("D:\\git\\ghoztty", job.out_repo.?);
}

test "a directory in no repository is a named failure, not an empty diff" {
    const tmp = std.process.getEnvVarOwned(testing.allocator, "TEMP") catch
        return error.SkipZigTest;
    defer testing.allocator.free(tmp);
    if (!worktree.realDirExists(tmp)) return error.SkipZigTest;

    const job = try testing.allocator.create(Job);
    job.* = .{
        .alloc = testing.allocator,
        .kind = .listing,
        .location = try testing.allocator.dupe(u8, "git-status:"),
        .directory = try testing.allocator.dupe(u8, tmp),
    };
    defer job.destroy();
    workListing(job);
    try testing.expectEqual(@as(?[]u8, null), job.out_repo);
    try testing.expect(job.out_failure != null);
    try testing.expectEqualStrings("Not a git repository", job.out_failure.?.view().title());
}

test "a bad revspec fails loudly instead of rendering as no changes" {
    if (!worktree.realDirExists("D:\\git\\ghoztty")) return error.SkipZigTest;
    const job = try testing.allocator.create(Job);
    job.* = .{
        .alloc = testing.allocator,
        .kind = .listing,
        .location = try testing.allocator.dupe(u8, "git-diff:no-such-ref-here..HEAD"),
        .directory = try testing.allocator.dupe(u8, "D:\\git\\ghoztty"),
    };
    defer job.destroy();
    workListing(job);
    try testing.expect(job.out_failure != null);
    try testing.expectEqual(
        @as([]const u8, "git could not produce this diff"),
        job.out_failure.?.view().title(),
    );
}

test "a finished patch publishes where its request asked to land (T3535)" {
    const alloc = testing.allocator;
    var probe = Probe.init(alloc);
    defer probe.deinit();

    // A patch job as Previous change issues it when it rolls back into the
    // previous file: scroll_to = "last". No thread: `complete` joins nothing.
    const job = try alloc.create(Job);
    job.* = .{
        .alloc = alloc,
        .kind = .patch,
        .location = try alloc.dupe(u8, "git-status:"),
        .scroll_to = "last",
    };
    job.file = .{ .path = try alloc.dupe(u8, "a.txt"), .status = .modified, .origin = .unstaged };
    job.out_patch = try alloc.dupe(u8, "@@ -1 +1 @@\n-a\n+b\n");
    probe.patch_slot.job = job;

    try testing.expectEqual(Completion.patch, probe.complete());
    try testing.expectEqualStrings("a.txt", probe.patch_path.?);
    try testing.expectEqualStrings("last", probe.patch_scroll.?);

    // A later patch with no landing request clears it rather than inheriting.
    const plain = try alloc.create(Job);
    plain.* = .{ .alloc = alloc, .kind = .patch, .location = try alloc.dupe(u8, "git-status:") };
    plain.file = .{ .path = try alloc.dupe(u8, "b.txt"), .status = .modified, .origin = .unstaged };
    probe.patch_slot.job = plain;
    try testing.expectEqual(Completion.patch, probe.complete());
    try testing.expect(probe.patch_scroll == null);
}

test "a synthesized untracked patch reads as an all-added file" {
    const alloc = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "new.txt", .data = "alpha\nbeta\n" });

    const root = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(root);

    const new_path = try alloc.dupe(u8, "new.txt");
    defer alloc.free(new_path);
    const patch = syntheticAddPatch(alloc, root, .{
        .path = new_path,
        .status = .added,
        .origin = .untracked,
    }).?;
    defer alloc.free(patch);
    try testing.expectEqualStrings(
        "diff --git a/new.txt b/new.txt\nnew file mode 100644\n--- /dev/null\n" ++
            "+++ b/new.txt\n@@ -0,0 +1,2 @@\n+alpha\n+beta\n",
        patch,
    );

    // A file with no trailing newline says so, exactly as git would.
    try tmp.dir.writeFile(.{ .sub_path = "tail.txt", .data = "only" });
    const tail_path = try alloc.dupe(u8, "tail.txt");
    defer alloc.free(tail_path);
    const tail = syntheticAddPatch(alloc, root, .{
        .path = tail_path,
        .status = .added,
        .origin = .untracked,
    }).?;
    defer alloc.free(tail);
    try testing.expect(std.mem.endsWith(u8, tail, "+only\n\\ No newline at end of file\n"));
}

test "a poll that lands on a busy probe is dropped; an explicit ask queues (T1654)" {
    // The whole of the wedge, in one table. An idle probe runs either kind
    // straight away; a busy one keeps the ask that a page is waiting on and
    // throws away the tick, because the worker already out is answering the
    // tick's own question.
    try testing.expectEqual(Disposition.start, disposition(false, .explicit));
    try testing.expectEqual(Disposition.start, disposition(false, .poll));
    try testing.expectEqual(Disposition.queue, disposition(true, .explicit));
    // The line under test. With `.queue` here, every tick that lands during a
    // listing re-spawns git the instant that listing completes, so a probe on a
    // repository slower than the interval is never idle for one message-loop
    // turn - which is both a core spent for nothing and a `!busy()` wait that
    // can never come true.
    try testing.expectEqual(Disposition.drop, disposition(true, .poll));
}

test "the poll entry point cannot queue, whatever the probe's want flags say" {
    var p = Probe.init(testing.allocator);
    defer p.deinit();
    // No window, so nothing spawns either way (see the test above this file's
    // request paths); what is asserted is the bookkeeping a queued ask leaves.
    p.pollListing("git-status:", null);
    try testing.expect(!p.want_listing);
    try testing.expectEqual(@as(u64, 0), p.deferred);
}

/// A throwaway repository for the T3038 tests, or null when git is not on this
/// machine. The caller owns the returned path and the tmp dir.
fn scratchRepo(tmp: *std.testing.TmpDir) ?[]u8 {
    const root = tmp.dir.realpathAlloc(testing.allocator, ".") catch return null;
    const made = git_run.captureAlloc(testing.allocator, &.{ git_binary, "-C", root, "init", "-q" }, 4096) orelse {
        testing.allocator.free(root);
        return null;
    };
    testing.allocator.free(made.bytes);
    if (!made.ok) {
        testing.allocator.free(root);
        return null;
    }
    return root;
}

fn statusJob(root: []const u8, poll: bool, known: ?u64) !*Job {
    const job = try testing.allocator.create(Job);
    job.* = .{
        .alloc = testing.allocator,
        .kind = .listing,
        .location = try testing.allocator.dupe(u8, "git-status:"),
        .directory = try testing.allocator.dupe(u8, root),
        .poll = poll,
        .known_fingerprint = known,
        .known_root = if (poll) try testing.allocator.dupe(u8, root) else null,
    };
    return job;
}

test "an idle poll answers unchanged from one fingerprint; an edit re-lists (T3038)" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = scratchRepo(&tmp) orelse return error.SkipZigTest;
    defer testing.allocator.free(root);
    try tmp.dir.writeFile(.{ .sub_path = "notes.txt", .data = "one\ntwo\n" });

    // The explicit listing records the fingerprint it was built from.
    const first = try statusJob(root, false, null);
    defer first.destroy();
    workListing(first);
    try testing.expect(first.out_failure == null);
    try testing.expect(!first.out_unchanged);
    const fp = first.out_fingerprint orelse return error.TestExpectedFingerprint;
    try testing.expectEqual(@as(usize, 1), first.out_files.items.len);
    try testing.expectEqual(@as(u32, 2), first.out_files.items[0].additions);

    // Nothing moved: the poll stops at the fingerprint and lists nothing.
    const idle = try statusJob(root, true, fp);
    defer idle.destroy();
    const before = git_run.spawned_on_thread;
    workListing(idle);
    try testing.expect(idle.out_unchanged);
    // The whole point: ONE git process, where a listing is six.
    try testing.expectEqual(@as(u64, 1), git_run.spawned_on_thread - before);
    try testing.expectEqual(@as(usize, 0), idle.out_files.items.len);

    // A content-only edit to a file already in the list still moves it.
    try tmp.dir.writeFile(.{ .sub_path = "notes.txt", .data = "one\ntwo\nthree\n" });
    const edited = try statusJob(root, true, fp);
    defer edited.destroy();
    workListing(edited);
    try testing.expect(!edited.out_unchanged);
    try testing.expect(edited.out_fingerprint.? != fp);
    try testing.expectEqual(@as(usize, 1), edited.out_files.items.len);
    try testing.expectEqual(@as(u32, 3), edited.out_files.items[0].additions);
}

test "an untracked file whose size and mtime have not moved keeps its count unread (T3038)" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = scratchRepo(&tmp) orelse return error.SkipZigTest;
    defer testing.allocator.free(root);
    try tmp.dir.writeFile(.{ .sub_path = "big.txt", .data = "a\nb\n" });
    const st = try tmp.dir.statFile("big.txt");

    // A remembered count no read could produce: if it survives, nothing re-read.
    var path = "big.txt".*;
    const prior = [_]UntrackedStat{.{ .path = &path, .size = st.size, .mtime = st.mtime, .additions = 999, .binary = false }};
    const job = try statusJob(root, false, null);
    defer job.destroy();
    job.prior_untracked = &prior;
    workListing(job);
    try testing.expectEqual(@as(usize, 1), job.out_files.items.len);
    try testing.expectEqual(@as(u32, 999), job.out_files.items[0].additions);
    // And the stat is carried forward for the next listing.
    try testing.expectEqual(@as(usize, 1), job.out_untracked.items.len);
    try testing.expectEqual(@as(u32, 999), job.out_untracked.items[0].additions);

    // A different size is a different file: counted again.
    const moved = [_]UntrackedStat{.{ .path = &path, .size = st.size + 1, .mtime = st.mtime, .additions = 999, .binary = false }};
    const again = try statusJob(root, false, null);
    defer again.destroy();
    again.prior_untracked = &moved;
    workListing(again);
    try testing.expectEqual(@as(u32, 2), again.out_files.items[0].additions);
}

test "closing a pane mid-listing does not wait out a slow git (T3045)" {
    if (comptime @import("builtin").os.tag != .windows) return error.SkipZigTest;

    // A `git` that is slow the way the real one is shaped: a launcher (cmd)
    // whose CHILD does the work and holds the output pipe, as Git for
    // Windows' `cmd\git.exe` does. Seven seconds per call, and a listing is
    // several calls, so a teardown that waits is unmistakable.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "git.cmd", .data = "@ping -n 8 127.0.0.1\r\n" });
    const stub_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(stub_dir);

    const old_path = try std.process.getEnvVarOwned(testing.allocator, "PATH");
    defer testing.allocator.free(old_path);
    const new_path = try std.fmt.allocPrint(testing.allocator, "{s};{s}", .{ stub_dir, old_path });
    defer testing.allocator.free(new_path);
    const name_w = try std.unicode.utf8ToUtf16LeAllocZ(testing.allocator, "PATH");
    defer testing.allocator.free(name_w);
    const new_w = try std.unicode.utf8ToUtf16LeAllocZ(testing.allocator, new_path);
    defer testing.allocator.free(new_w);
    const old_w = try std.unicode.utf8ToUtf16LeAllocZ(testing.allocator, old_path);
    defer testing.allocator.free(old_w);
    _ = w32.SetEnvironmentVariableW(name_w, new_w);
    defer _ = w32.SetEnvironmentVariableW(name_w, old_w);

    var p = Probe.init(testing.allocator);
    // No window: the worker runs and posts nothing, which is all this needs.
    p.spawn(try statusJob(stub_dir, false, null));
    try testing.expect(p.busy());
    // Let the first git get going, so the close lands mid-command.
    std.Thread.sleep(400 * std.time.ns_per_ms);

    var timer = try std.time.Timer.start();
    p.deinit();
    const elapsed_ms = timer.read() / std.time.ns_per_ms;
    // Before T3045 this was the stub's seven seconds at least; the user saw it
    // as the whole app frozen. Loose, so a loaded box cannot flake it.
    try testing.expect(elapsed_ms < 2_000);
}

/// A probe that can spawn without a window: a completion callback that only
/// counts, which is all `canComplete` needs (T3114 tests).
const CountingNotify = struct {
    posts: std.atomic.Value(u32) = .init(0),
    fn func(ctx: *anyopaque) void {
        const self: *CountingNotify = @ptrCast(@alignCast(ctx));
        _ = self.posts.fetchAdd(1, .release);
    }
    fn notify(self: *CountingNotify) Notify {
        return .{ .ctx = self, .func = func };
    }
};

/// Put `dir` first on PATH holding a `git.cmd` that takes seven seconds, the
/// T3045 shape. Returns the old PATH for `restoreSlowGit`.
fn installSlowGit(tmp: *std.testing.TmpDir) !struct { old: []u8, dir: []u8 } {
    try tmp.dir.writeFile(.{ .sub_path = "git.cmd", .data = "@ping -n 8 127.0.0.1\r\n" });
    const stub_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    errdefer testing.allocator.free(stub_dir);
    const old_path = try std.process.getEnvVarOwned(testing.allocator, "PATH");
    errdefer testing.allocator.free(old_path);
    const new_path = try std.fmt.allocPrint(testing.allocator, "{s};{s}", .{ stub_dir, old_path });
    defer testing.allocator.free(new_path);
    try setPathVar(new_path);
    return .{ .old = old_path, .dir = stub_dir };
}

fn setPathVar(value: []const u8) !void {
    const name_w = try std.unicode.utf8ToUtf16LeAllocZ(testing.allocator, "PATH");
    defer testing.allocator.free(name_w);
    const value_w = try std.unicode.utf8ToUtf16LeAllocZ(testing.allocator, value);
    defer testing.allocator.free(value_w);
    _ = w32.SetEnvironmentVariableW(name_w, value_w);
}

/// A file list of one untracked file, as a finished listing would publish it.
/// An untracked file's patch is read off disk rather than asked of git, so the
/// patch side of these tests never touches the slow stub.
fn seedUntracked(p: *Probe, repo: []const u8, path: []const u8) !void {
    p.repo = try testing.allocator.dupe(u8, repo);
    try p.files.append(testing.allocator, .{
        .path = try testing.allocator.dupe(u8, path),
        .status = .added,
        .origin = .untracked,
        .additions = 1,
    });
}

fn waitPatchDone(p: *const Probe, ms: u64) bool {
    var waited: u64 = 0;
    while (waited < ms) : (waited += 10) {
        if (p.patch_slot.finished()) return true;
        std.Thread.sleep(10 * std.time.ns_per_ms);
    }
    return false;
}

test "a click on a file does not wait behind a running listing (T3114)" {
    if (comptime @import("builtin").os.tag != .windows) return error.SkipZigTest;

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const slow = try installSlowGit(&tmp);
    defer {
        setPathVar(slow.old) catch {};
        testing.allocator.free(slow.old);
    }
    defer testing.allocator.free(slow.dir);
    try tmp.dir.writeFile(.{ .sub_path = "new.txt", .data = "hello\n" });

    var counter: CountingNotify = .{};
    var p = Probe.init(testing.allocator);
    defer p.deinit();
    p.attachNotify(counter.notify());
    try seedUntracked(&p, slow.dir, "new.txt");

    // A refresh of the list goes out against the seven-second git ...
    p.requestListing("git-status:", slow.dir);
    try testing.expect(p.listing_slot.busy());

    // ... and the reader clicks a file while it runs. Before T3114 this was
    // parked behind the listing (deferred += 1) and fetched seven seconds on.
    var timer = try std.time.Timer.start();
    p.requestPatch("git-status:", 0, "first");
    try testing.expectEqual(@as(u64, 0), p.deferred);
    try testing.expect(p.patch_slot.busy());
    try testing.expect(waitPatchDone(&p, 3_000));

    // The patch is taken while the listing is still out, and taking it does
    // not join the listing's worker (which would block for the stub's seven
    // seconds on the GUI thread).
    try testing.expectEqual(Completion.patch, p.complete());
    const elapsed_ms = timer.read() / std.time.ns_per_ms;
    try testing.expect(elapsed_ms < 3_000);
    try testing.expectEqualStrings("new.txt", p.patch_path.?);
    try testing.expect(std.mem.indexOf(u8, p.patch.?, "+hello") != null);
    try testing.expectEqualStrings("first", p.patch_scroll.?);
    try testing.expect(p.listing_slot.busy());
    try testing.expect(p.busy());
    // A second post with nothing else landed takes nothing.
    try testing.expectEqual(Completion.none, p.complete());
    // Teardown cancels the slow listing rather than waiting it out (T3045).
}

test "patch asks coalesce to the newest, and a poll is dropped only behind a listing (T3114)" {
    if (comptime @import("builtin").os.tag != .windows) return error.SkipZigTest;

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "a.txt", .data = "a\n" });
    try tmp.dir.writeFile(.{ .sub_path = "b.txt", .data = "b\n" });
    try tmp.dir.writeFile(.{ .sub_path = "c.txt", .data = "c\n" });
    const root = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(root);

    var counter: CountingNotify = .{};
    var p = Probe.init(testing.allocator);
    defer p.deinit();
    p.attachNotify(counter.notify());
    try seedUntracked(&p, root, "a.txt");
    try p.files.append(testing.allocator, .{ .path = try testing.allocator.dupe(u8, "b.txt"), .status = .added, .origin = .untracked });
    try p.files.append(testing.allocator, .{ .path = try testing.allocator.dupe(u8, "c.txt"), .status = .added, .origin = .untracked });

    // Three clicks in a row: the first runs, the next two coalesce to the last.
    p.requestPatch("git-status:", 0, null);
    p.requestPatch("git-status:", 1, null);
    p.requestPatch("git-status:", 2, "last");
    try testing.expectEqual(@as(u64, 2), p.deferred);
    try testing.expectEqualStrings("c.txt", p.want_patch.?);

    // A patch out does not make a poll's listing slot busy: the tick would
    // start (no git here, so no listing is asked for; only the rule).
    try testing.expectEqual(Disposition.start, disposition(p.listing_slot.busy(), .poll));

    try testing.expect(waitPatchDone(&p, 3_000));
    try testing.expectEqual(Completion.patch, p.complete());
    try testing.expectEqualStrings("a.txt", p.patch_path.?);

    // The deferred ask is re-issued BY PATH: a listing that landed meanwhile
    // reordered the files, and the patch still follows c.txt.
    std.mem.swap(Entry, &p.files.items[0], &p.files.items[2]);
    p.drainDeferred("git-status:", root);
    try testing.expect(p.want_patch == null);
    try testing.expect(waitPatchDone(&p, 3_000));
    try testing.expectEqual(Completion.patch, p.complete());
    try testing.expectEqualStrings("c.txt", p.patch_path.?);
    try testing.expectEqualStrings("last", p.patch_scroll.?);
    try testing.expect(!p.busy());
}
