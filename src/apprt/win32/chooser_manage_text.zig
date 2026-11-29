//! The words of the machine chooser's Rename and Remove from Account flows
//! (T176 on win32, T3814 on GTK): the prompt, the confirmation, and the
//! status line a failure leaves. One copy so the two frontends cannot drift;
//! win32 converts them to UTF-16 at comptime, GTK takes them as they are.
//!
//! The menu itself (which rows get which items) is `chooser_menu`; this file
//! is only what the flows behind two of its items SAY.
//!
//! No OS imports, so it runs in every app-runtime test lane.

const std = @import("std");

/// The rename prompt (Mac `promptRename`).
pub const rename_title = "Rename this machine";
pub const rename_body = "Enter a new name for this device.";
pub const rename_ok = "Rename";

/// The removal confirmation. Destructive: the frontend must make Cancel the
/// default so Enter never approves it.
pub const remove_title = "Remove this machine from your account?";
pub const remove_body = "This deletes the device from the relay and revokes its credential. " ++
    "The agent on that machine will no longer be able to connect.";
pub const remove_ok = "Remove";

/// Said instead of acting when the chooser holds no account token.
pub const not_signed_in = "Not signed in \u{2014} use Sign in with Google above.";

/// Status-line text for a failed rename.
pub fn renameError(err: anyerror) []const u8 {
    return switch (err) {
        error.Unauthorized => "Session expired \u{2014} sign in again above.",
        error.NotFound => "That machine is no longer on this account.",
        error.BadResponse => "The relay's reply to the rename made no sense.",
        else => "Couldn't rename that machine \u{2014} is the relay reachable?",
    };
}

/// What a failed removal means for the user. `error.NotFound` is not a
/// failure: the device is already gone, which is what they asked for, so the
/// frontend drops the row as if the DELETE had succeeded.
pub const RemoveOutcome = union(enum) {
    removed,
    failed: []const u8,
};

pub fn removeOutcome(err: ?anyerror) RemoveOutcome {
    const e = err orelse return .removed;
    return switch (e) {
        error.NotFound => .removed,
        error.Unauthorized => .{ .failed = "Session expired \u{2014} sign in again above." },
        else => .{ .failed = "Couldn't remove that machine \u{2014} is the relay reachable?" },
    };
}

const testing = std.testing;

test "rename errors name the cause the user can act on" {
    try testing.expectEqualStrings("Session expired \u{2014} sign in again above.", renameError(error.Unauthorized));
    try testing.expectEqualStrings("That machine is no longer on this account.", renameError(error.NotFound));
    try testing.expectEqualStrings("The relay's reply to the rename made no sense.", renameError(error.BadResponse));
    try testing.expectEqualStrings("Couldn't rename that machine \u{2014} is the relay reachable?", renameError(error.ConnectionRefused));
}

test "remove: success and an already-gone device both remove the row" {
    try testing.expect(removeOutcome(null) == .removed);
    try testing.expect(removeOutcome(error.NotFound) == .removed);
}

test "remove: an expired session and a dead relay say different things" {
    try testing.expectEqualStrings("Session expired \u{2014} sign in again above.", removeOutcome(error.Unauthorized).failed);
    try testing.expectEqualStrings("Couldn't remove that machine \u{2014} is the relay reachable?", removeOutcome(error.ConnectionRefused).failed);
}

test "every caption converts to UTF-16 at comptime (win32 takes them that way)" {
    inline for (.{ rename_title, rename_body, rename_ok, remove_title, remove_body, remove_ok, not_signed_in }) |s| {
        const w = std.unicode.utf8ToUtf16LeStringLiteral(s);
        try testing.expect(w.len > 0);
    }
}
