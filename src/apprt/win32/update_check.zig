//! Pure logic for the Windows update check (T24): scan the GitHub
//! releases-list JSON for the newest `win-v*` tag and decide whether it is
//! newer than the running build. No OS calls, so the tests run in every
//! app-runtime lane (the hero_math/dim_math pattern). The WinINet fetch and
//! balloon UI live in App.zig.
//!
//! Channel design (recorded in windows-parity-details.md T24): Windows
//! builds are published as GitHub releases on dzearing/ghoztty tagged
//! `win-vX.Y.Z` (created with --latest=false so the Mac releases/latest
//! flow is untouched). The releases-list API returns newest-first, so the
//! FIRST `"tag_name":"win-v..."` occurrence is the latest Windows release.
const std = @import("std");

/// The tag prefix that marks a Windows release. Everything after it in the
/// tag is the semantic version ("win-v1.4.1" -> "1.4.1").
pub const tag_prefix = "win-v";

/// GitHub API compact-JSON needle. The API emits no space after the colon;
/// this matches the long-standing assumption in the original vendored
/// update check (which scanned `"tag_name":"` the same way).
const needle = "\"tag_name\":\"" ++ tag_prefix;

/// Find the newest win-v release tag in a GitHub /releases list response
/// and return its version text (the part after "win-v", e.g. "1.4.1").
/// Returns null if no win-v tag is present. The slice points into `json`.
pub fn findLatestWinVersion(json: []const u8) ?[]const u8 {
    const start = std.mem.indexOf(u8, json, needle) orelse return null;
    const ver_start = start + needle.len;
    const ver_end = std.mem.indexOfScalarPos(u8, json, ver_start, '"') orelse return null;
    if (ver_end == ver_start) return null;
    return json[ver_start..ver_end];
}

/// True if `latest_text` parses as a semantic version strictly newer than
/// `current`. Unparseable versions are never "newer" (fail closed: no
/// nagging on garbage data).
pub fn isNewer(current: std.SemanticVersion, latest_text: []const u8) bool {
    const latest = std.SemanticVersion.parse(latest_text) catch return false;
    return latest.order(current) == .gt;
}

test "findLatestWinVersion: first win-v among mac releases wins" {
    const testing = std.testing;
    // Releases list is newest-first; mac tags (v1.17.0) must be skipped and
    // the first win-v hit (the newest Windows release) returned, not later
    // ones.
    const json =
        "[{\"tag_name\":\"v1.17.0\",\"name\":\"Ghoztty v1.17.0\"}," ++
        "{\"tag_name\":\"win-v1.5.0\",\"name\":\"Ghoztty for Windows\"}," ++
        "{\"tag_name\":\"v1.16.2\"},{\"tag_name\":\"win-v1.4.1\"}]";
    try testing.expectEqualStrings("1.5.0", findLatestWinVersion(json).?);
}

test "findLatestWinVersion: no win-v tag" {
    const testing = std.testing;
    try testing.expect(findLatestWinVersion(
        "[{\"tag_name\":\"v1.17.0\"},{\"tag_name\":\"v1.16.2\"}]",
    ) == null);
    try testing.expect(findLatestWinVersion("") == null);
    try testing.expect(findLatestWinVersion("not json at all") == null);
}

test "findLatestWinVersion: truncated/malformed tail" {
    const testing = std.testing;
    // Needle present but the closing quote is missing (truncated response).
    try testing.expect(findLatestWinVersion("{\"tag_name\":\"win-v1.4.1") == null);
    // Empty version text.
    try testing.expect(findLatestWinVersion("{\"tag_name\":\"win-v\"}") == null);
}

test "isNewer: strict semver ordering" {
    const testing = std.testing;
    const current: std.SemanticVersion = .{ .major = 1, .minor = 4, .patch = 1 };
    try testing.expect(isNewer(current, "1.4.2"));
    try testing.expect(isNewer(current, "1.5.0"));
    try testing.expect(isNewer(current, "2.0.0"));
    try testing.expect(!isNewer(current, "1.4.1"));
    try testing.expect(!isNewer(current, "1.4.0"));
    try testing.expect(!isNewer(current, "0.9.9"));
    // Unparseable never notifies.
    try testing.expect(!isNewer(current, "banana"));
    try testing.expect(!isNewer(current, ""));
}

test "isNewer: build metadata on current is ignored (release exe stamp)" {
    const testing = std.testing;
    // Release exes are stamped "-Dversion-string=X.Y.Z+<commit>"; the build
    // metadata must not affect ordering (1.4.1+abc1234 vs win-v1.4.1 is up
    // to date, not an update).
    const current = try std.SemanticVersion.parse("1.4.1+abc1234");
    try testing.expect(!isNewer(current, "1.4.1"));
    try testing.expect(isNewer(current, "1.4.2"));
}

test "isNewer: dev pre-release is older than its release" {
    const testing = std.testing;
    // Git-derived dev versions look like "1.9.0-dev+hash"; semver orders
    // pre-releases BELOW the release, so a published win-v1.9.0 would
    // notify a 1.9.0-dev build. Dev builds never auto-check (build flag
    // gates them), so this is only reachable via the explicit env hook.
    const current = try std.SemanticVersion.parse("1.9.0-dev+0000000");
    try testing.expect(isNewer(current, "1.9.0"));
    try testing.expect(!isNewer(current, "1.8.9"));
}

/// What triggered a check. The manual arm is a user who asked; the automatic
/// arm is the launch check and the timer behind it.
pub const Trigger = enum { automatic, manual };

/// What a check that has already established `latest` is newer should do.
pub const Notify = enum {
    /// Raise the offer: balloon, and the pre-download behind it.
    offer,
    /// Stay quiet. Only ever the answer for an AUTOMATIC check that has
    /// already offered this exact version recently (see `decideNotify`).
    suppress,
};

/// How long an automatic offer suppresses itself for (T1563). The dedupe used
/// to be permanent per version, which is right for the hour after the user
/// clicks "Later" and wrong by the next day: nothing bounded how far behind a
/// still-open terminal could drift while the app said nothing. A day is the
/// floor because a day is this project's publishing cadence — a user who
/// defers an offer hears about it again tomorrow at the latest, and never more
/// than once a day.
pub const offer_expiry_ms: i64 = 24 * 60 * 60 * 1000;

/// Whether a check that found `latest` should raise a notification.
///
/// `already_offered` is the version this app has already told the user about
/// (null: nothing offered yet in this process), and `offered_at_ms` is when it
/// said so, on the same clock as `now_ms`.
///
/// T1171 made the automatic check REPEAT while the app runs (a terminal that
/// stays open for days used to ask exactly once, at launch, so a release
/// published at 08:00 was invisible until the next restart). Repeating a
/// question repeats its answer, and an hourly balloon for a version the user
/// has already seen — and possibly already declined with "Later" — is nagging,
/// not delivery. So an automatic offer is made once per VERSION per
/// `offer_expiry_ms`: the same version stays quiet for a day, a newer one
/// speaks up immediately.
///
/// **A manual check is never suppressed** (T1563). It is the user asking a
/// direct question, and the answer to a direct question is what was found,
/// every time — including a version they have already been offered and
/// deferred. Before this the manual arm relied on its CALLER passing null for
/// `already_offered`: a convention living two functions away from the rule it
/// enforced, asserted by nothing, and a one-line edit in either place from
/// answering a user who asked with silence.
pub fn decideNotify(
    trigger: Trigger,
    already_offered: ?[]const u8,
    offered_at_ms: i64,
    latest: []const u8,
    now_ms: i64,
) Notify {
    if (trigger == .manual) return .offer;
    const offered = already_offered orelse return .offer;
    if (!std.mem.eql(u8, offered, latest)) return .offer;
    if (now_ms -| offered_at_ms >= offer_expiry_ms) return .offer;
    return .suppress;
}

test "decideNotify: an automatic check offers a version once, then stays quiet" {
    const testing = std.testing;
    const t0: i64 = 1_000_000;
    try testing.expectEqual(Notify.offer, decideNotify(.automatic, null, 0, "1.5.0", t0));
    try testing.expectEqual(Notify.suppress, decideNotify(.automatic, "1.5.0", t0, "1.5.0", t0));
    // A newer release after the user deferred the last one is news again.
    try testing.expectEqual(Notify.offer, decideNotify(.automatic, "1.5.0", t0, "1.6.0", t0));
    // Text comparison, not semver: the check only ever passes a version it has
    // already established is newer than the running build.
    try testing.expectEqual(Notify.offer, decideNotify(.automatic, "1.5.0", t0, "1.4.0", t0));
    try testing.expectEqual(Notify.suppress, decideNotify(.automatic, "", t0, "", t0));
}

test "decideNotify: the automatic suppression expires after a day" {
    const testing = std.testing;
    const t0: i64 = 1_000_000;
    // Still inside the day: quiet, which is T1171's whole point.
    try testing.expectEqual(
        Notify.suppress,
        decideNotify(.automatic, "1.5.0", t0, "1.5.0", t0 + offer_expiry_ms - 1),
    );
    // A day later the offer is made again rather than the user drifting
    // silently further behind (T1563).
    try testing.expectEqual(
        Notify.offer,
        decideNotify(.automatic, "1.5.0", t0, "1.5.0", t0 + offer_expiry_ms),
    );
    // A clock that went backwards (a system time change) must not turn the
    // suppression permanent OR make it speak on every tick; saturating
    // subtraction keeps it quiet until an honest `now` expires it.
    try testing.expectEqual(
        Notify.suppress,
        decideNotify(.automatic, "1.5.0", t0, "1.5.0", t0 - 5_000),
    );
}

test "decideNotify: a manual check is never suppressed" {
    const testing = std.testing;
    const t0: i64 = 1_000_000;
    // T1563: the exact state the user hit - this version already offered,
    // seconds ago, and the user asks anyway. Asking always answers.
    try testing.expectEqual(Notify.offer, decideNotify(.manual, "1.36.23", t0, "1.36.23", t0 + 1_000));
    try testing.expectEqual(Notify.offer, decideNotify(.manual, null, 0, "1.36.23", t0));
}

/// Why a releases fetch did not produce a body worth scanning (T3991). The
/// WinINet arm in App.zig fills it from the response's status line and
/// headers; everything that decides what those MEAN lives here so it is
/// unit-tested in every lane.
///
/// The defect this exists for: the fetch never read the HTTP status, so a
/// GitHub refusal - a 403 "API rate limit exceeded", a 5xx, a captive-portal
/// page - was scanned like a releases list, contained no `win-v` tag, and a
/// MANUAL check answered "Ghoztty is up to date". Only a 200 body may mean
/// "there is no Windows release".
pub const FetchFailure = struct {
    /// The HTTP status, or 0 when none was read (a transport failure).
    status: u32 = 0,
    /// Minutes until the server says asking again will work, from
    /// `Retry-After` or `X-RateLimit-Reset`; null when it did not say.
    retry_minutes: ?u32 = null,
    /// The server said the refusal is a rate limit.
    rate_limited: bool = false,
};

/// One word for the worker thread to hand the GUI thread across an atomic:
/// 0 means "nothing more known". Bit 63 marks a recorded failure, bit 62 the
/// rate limit, bits 32..61 the retry minutes plus one (0 = unknown), bits
/// 0..31 the status.
pub fn packFailure(f: FetchFailure) u64 {
    var w: u64 = @as(u64, 1) << 63;
    if (f.rate_limited) w |= @as(u64, 1) << 62;
    if (f.retry_minutes) |m| w |= (@as(u64, @min(m, (1 << 29) - 1)) + 1) << 32;
    return w | f.status;
}

pub fn unpackFailure(w: u64) ?FetchFailure {
    if (w & (@as(u64, 1) << 63) == 0) return null;
    const m: u32 = @intCast((w >> 32) & ((1 << 30) - 1));
    return .{
        .status = @truncate(w),
        .rate_limited = w & (@as(u64, 1) << 62) != 0,
        .retry_minutes = if (m == 0) null else m - 1,
    };
}

test "packFailure: round trips, and 0 is nothing known" {
    const testing = std.testing;
    try testing.expectEqual(@as(?FetchFailure, null), unpackFailure(0));
    const cases = [_]FetchFailure{
        .{},
        .{ .status = 500 },
        .{ .status = 403, .rate_limited = true },
        .{ .status = 403, .rate_limited = true, .retry_minutes = 0 },
        .{ .status = 429, .rate_limited = true, .retry_minutes = 1440 },
    };
    for (cases) |c| try testing.expectEqual(@as(?FetchFailure, c), unpackFailure(packFailure(c)));
}

/// Is a response with this status a releases list we may scan? Anything else
/// is a failed check, never "no release".
pub fn statusIsFeed(status: u32) bool {
    return status == 200;
}

/// Classify a non-200 response. `remaining` is the `X-RateLimit-Remaining`
/// header text, `reset` the `X-RateLimit-Reset` epoch-seconds text,
/// `retry_after` the `Retry-After` seconds text; any may be null. `now_s` is
/// the current epoch-seconds time.
///
/// GitHub signals its primary limit as a 403 (sometimes 429) with
/// `X-RateLimit-Remaining: 0`, and its secondary limit as a 403/429 with
/// `Retry-After`. A 429 is a rate limit by definition.
pub fn classifyFailure(
    status: u32,
    remaining: ?[]const u8,
    reset: ?[]const u8,
    retry_after: ?[]const u8,
    now_s: i64,
) FetchFailure {
    var out: FetchFailure = .{ .status = status };
    const rem: ?u64 = parseHeaderInt(u64, remaining);
    const after_s: ?i64 = parseHeaderInt(i64, retry_after);
    const reset_s: ?i64 = parseHeaderInt(i64, reset);

    out.rate_limited = status == 429 or
        (status == 403 and ((rem != null and rem.? == 0) or after_s != null));
    if (!out.rate_limited) return out;

    if (after_s) |s| {
        out.retry_minutes = minutesCeil(s);
    } else if (reset_s) |r| {
        out.retry_minutes = minutesCeil(r - now_s);
    }
    return out;
}

fn parseHeaderInt(comptime T: type, text: ?[]const u8) ?T {
    const t = text orelse return null;
    return std.fmt.parseInt(T, std.mem.trim(u8, t, " \t\r\n"), 10) catch null;
}

/// Whole minutes, rounded up, never below 1: "try again in 0 minutes" is not
/// an answer, and a reset already in the past still wants a moment.
fn minutesCeil(seconds: i64) u32 {
    if (seconds <= 60) return 1;
    const m = @divFloor(seconds + 59, 60);
    return @intCast(@min(m, 24 * 60));
}

/// The sentence a user who ASKED is shown when the check failed. `failure`
/// null is a failure with nothing more known (a transport error).
pub fn failureText(buf: []u8, failure: ?FetchFailure) []const u8 {
    const generic = "Ghoztty could not check for updates.";
    const f = failure orelse return generic;
    if (f.rate_limited) {
        if (f.retry_minutes) |m| {
            return std.fmt.bufPrint(
                buf,
                "Ghoztty could not check for updates: GitHub is limiting requests from this network. Try again in about {d} minute{s}.",
                .{ m, if (m == 1) "" else "s" },
            ) catch generic;
        }
        return "Ghoztty could not check for updates: GitHub is limiting requests from this network. Try again later.";
    }
    if (f.status != 0) {
        return std.fmt.bufPrint(
            buf,
            "Ghoztty could not check for updates: GitHub answered HTTP {d}.",
            .{f.status},
        ) catch generic;
    }
    return generic;
}

test "statusIsFeed: only a 200 is a releases list" {
    const testing = std.testing;
    try testing.expect(statusIsFeed(200));
    // T3991: each of these used to be scanned, find no win-v tag, and answer
    // "up to date".
    for ([_]u32{ 0, 204, 301, 304, 403, 404, 429, 500, 502, 503 }) |s| {
        try testing.expect(!statusIsFeed(s));
    }
}

test "classifyFailure: GitHub's primary rate limit" {
    const testing = std.testing;
    const now: i64 = 1_800_000_000;
    // The exact shape of the reported refusal: 403, nothing remaining, a
    // reset 30 minutes out.
    const f = classifyFailure(403, "0", "1800001800", null, now);
    try testing.expect(f.rate_limited);
    try testing.expectEqual(@as(u32, 403), f.status);
    try testing.expectEqual(@as(?u32, 30), f.retry_minutes);
    // 90 seconds rounds UP: "1 minute" for 90s sends them back too early.
    try testing.expectEqual(@as(?u32, 2), classifyFailure(403, "0", "1800000090", null, now).retry_minutes);
    // A reset already past still says "a minute", never 0 or negative.
    try testing.expectEqual(@as(?u32, 1), classifyFailure(403, "0", "1799999000", null, now).retry_minutes);
    // No reset header: still a rate limit, just without a time.
    const g = classifyFailure(403, "0", null, null, now);
    try testing.expect(g.rate_limited);
    try testing.expectEqual(@as(?u32, null), g.retry_minutes);
}

test "classifyFailure: secondary limits and 429" {
    const testing = std.testing;
    const now: i64 = 1_800_000_000;
    const f = classifyFailure(403, "12", null, "120", now);
    try testing.expect(f.rate_limited);
    try testing.expectEqual(@as(?u32, 2), f.retry_minutes);
    // Retry-After wins over the reset clock when both are present.
    try testing.expectEqual(@as(?u32, 1), classifyFailure(429, "0", "1800003600", "30", now).retry_minutes);
    try testing.expect(classifyFailure(429, null, null, null, now).rate_limited);
}

test "classifyFailure: a refusal that is not a rate limit" {
    const testing = std.testing;
    const now: i64 = 1_800_000_000;
    // A 403 with budget left is some other refusal (a blocked token, a proxy).
    try testing.expect(!classifyFailure(403, "41", "1800001800", null, now).rate_limited);
    try testing.expect(!classifyFailure(403, null, null, null, now).rate_limited);
    const e = classifyFailure(500, null, null, null, now);
    try testing.expect(!e.rate_limited);
    try testing.expectEqual(@as(?u32, null), e.retry_minutes);
    // Garbage header text is ignored, not trusted.
    try testing.expect(!classifyFailure(403, "lots", "soon", null, now).rate_limited);
}

test "failureText: says why, and never says up to date" {
    const testing = std.testing;
    var buf: [256]u8 = undefined;
    const rl = failureText(&buf, .{ .status = 403, .rate_limited = true, .retry_minutes = 30 });
    try testing.expect(std.mem.indexOf(u8, rl, "limiting requests") != null);
    try testing.expect(std.mem.indexOf(u8, rl, "about 30 minutes") != null);
    try testing.expect(std.mem.indexOf(u8, failureText(&buf, .{ .status = 403, .rate_limited = true, .retry_minutes = 1 }), "about 1 minute.") != null);
    try testing.expect(std.mem.indexOf(u8, failureText(&buf, .{ .status = 403, .rate_limited = true }), "Try again later") != null);
    try testing.expect(std.mem.indexOf(u8, failureText(&buf, .{ .status = 500 }), "HTTP 500") != null);
    try testing.expectEqualStrings("Ghoztty could not check for updates.", failureText(&buf, null));
    try testing.expectEqualStrings("Ghoztty could not check for updates.", failureText(&buf, .{}));
    for ([_]?FetchFailure{ null, .{}, .{ .status = 500 }, .{ .status = 403, .rate_limited = true } }) |f| {
        try testing.expect(std.mem.indexOf(u8, failureText(&buf, f), "up to date") == null);
    }
}
