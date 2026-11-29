//! What a GTK window says when New Window from a remote window cannot reach
//! that window's machine (T3827). The pure half, no GTK imports, so the
//! `none` lane tests it.
//!
//! New Window from a pane riding a remote machine re-dials that machine
//! (Mac `newWindowInheritingRemote`, win32 `App.newWindowFrom`'s T68 arm),
//! and a failed re-dial says so rather than silently opening a LOCAL window
//! the user would mistake for the remote one. The sentences are win32's
//! `showRemoteOpenFailed` word for word; GTK shows them as a toast on the
//! window the click came from.
const std = @import("std");

pub const Machine = enum { tcp, relay };

pub const Failure = enum {
    /// Did not answer, or refused the bearer.
    unreachable_machine,
    /// Answered, and disagrees about the protocol.
    incompatible,
};

/// The toast for `failure` on a `machine` window. One line: a toast has no
/// room for win32's two-line dialog, so its line break becomes a space.
pub fn text(machine: Machine, failure: Failure) [:0]const u8 {
    if (failure == .incompatible)
        return "That machine runs a different version of Ghoztty. Update one side, then try again.";
    return switch (machine) {
        .tcp => "Couldn't open a new window on the remote machine. Is its agent still running?",
        .relay => "Couldn't open a new window on the remote machine. Is its agent still running (and are you signed in)?",
    };
}

test "T3827: a failed re-dial from a remote window says which way it failed, in win32's words" {
    const t = std.testing;
    try t.expectEqualStrings(
        "Couldn't open a new window on the remote machine. Is its agent still running?",
        text(.tcp, .unreachable_machine),
    );
    // A relay window names the sign-in, which is the other way it can fail.
    try t.expect(std.mem.endsWith(u8, text(.relay, .unreachable_machine), "(and are you signed in)?"));
    // A version mismatch is the same sentence on either kind of machine.
    try t.expectEqualStrings(text(.tcp, .incompatible), text(.relay, .incompatible));
    try t.expect(std.mem.startsWith(u8, text(.relay, .incompatible), "That machine runs a different version"));
    // One line each: a toast shows one.
    for ([_]Machine{ .tcp, .relay }) |m| for ([_]Failure{ .unreachable_machine, .incompatible }) |f| {
        try t.expect(std.mem.indexOfScalar(u8, text(m, f), '\n') == null);
    };
}
