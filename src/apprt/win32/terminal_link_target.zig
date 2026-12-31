//! T4677: terminal output is untrusted, including the full URI behind an OSC 8 label.
const std = @import("std");
const banner_link = @import("banner_link.zig");

fn cleanUri(target: []const u8) bool {
    for (target) |c| if (c <= ' ' or c == 0x7f or c == '\\' or c == '"') return false;
    return std.unicode.utf8ValidateSlice(target);
}

pub fn isWeb(target: []const u8) bool {
    if (!std.ascii.startsWithIgnoreCase(target, "https://") and
        !std.ascii.startsWithIgnoreCase(target, "http://")) return false;
    if (!cleanUri(target)) return false;
    const uri = std.Uri.parse(target) catch return false;
    return uri.host != null and !uri.host.?.isEmpty();
}

/// Other explicit schemes recognized by config/url.zig retain their old Ctrl
/// gesture. file: is intentionally absent; it must pass the same path checks.
pub fn ctrlScheme(target: []const u8) bool {
    if (!cleanUri(target)) return false;
    for ([_][]const u8{ "mailto:", "ftp://", "ssh:", "git://", "tel:", "magnet:", "ipfs://", "ipns://", "gemini://", "gopher://", "news:" }) |prefix| {
        if (target.len > prefix.len and std.ascii.startsWithIgnoreCase(target, prefix)) return true;
    }
    return false;
}

test "bare terminal documents require a relative directory, never a scheme or drive-relative path" {
    for ([_][]const u8{ "src/main.zig", "my-dir.v2/sub/doc.md", "_notes/a.txt", ".github/workflows/build.yml" }) |raw|
        try std.testing.expect(bareRelative(raw));
    for ([_][]const u8{ "note.md", "C:src/main.zig", "D:/a.txt", "file:///D:/a.txt", "shell:test/a.txt", "src/x:stream.md", "//host/a.md", "src\\a.md" }) |raw|
        try std.testing.expect(!bareRelative(raw));
}

/// The `bare_relative_path_prefix` form in config/url.zig requires a
/// directory and a forward slash; a bare filename is still just text.
pub fn bareRelative(raw: []const u8) bool {
    const slash = std.mem.indexOfScalar(u8, raw, '/') orelse return false;
    if (slash == 0 or slash + 1 == raw.len or std.mem.indexOfScalar(u8, raw, ':') != null) return false;
    const start: usize = if (raw[0] == '.') 1 else 0;
    if (start == slash) return false;
    for (raw[start..slash], 0..) |c, i| {
        if (std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80) continue;
        if (i > 0 and (c == '-' or c == '.')) continue;
        return false;
    }
    return true;
}

fn deviceName(part: []const u8) bool {
    const name = std.mem.trimEnd(u8, part[0 .. std.mem.indexOfScalar(u8, part, '.') orelse part.len], " ");
    for ([_][]const u8{ "con", "prn", "aux", "nul", "conin$", "conout$" }) |device| {
        if (std.ascii.eqlIgnoreCase(name, device)) return true;
    }
    if (name.len < 4 or (!std.ascii.eqlIgnoreCase(name[0..3], "com") and !std.ascii.eqlIgnoreCase(name[0..3], "lpt"))) return false;
    // Windows also recognizes superscript 1, 2 and 3 as port numbers.
    return (name.len == 4 and std.ascii.isDigit(name[3])) or
        (name.len == 5 and name[3] == 0xc2 and (name[4] == 0xb9 or name[4] == 0xb2 or name[4] == 0xb3));
}

/// Only drive-rooted documents. A shell handler must never see an arbitrary
/// OSC 8 scheme, a UNC/device namespace, a stream, or an executable path.
pub fn document(raw: []const u8, buf: []u8) ?[]const u8 {
    if (std.ascii.startsWithIgnoreCase(raw, "file:") and std.mem.indexOfAny(u8, raw, "?#") != null) return null;
    const path = banner_link.filePath(raw, buf) orelse return null;
    if (path.len < 4 or !std.ascii.isAlphabetic(path[0]) or path[1] != ':' or
        (path[2] != '/' and path[2] != '\\') or !std.unicode.utf8ValidateSlice(path)) return null;
    for (path[3..]) |c| if (c < ' ' or c == 0x7f or std.mem.indexOfScalar(u8, ":\"*?<>|", c) != null) return null;
    var parts = std.mem.splitAny(u8, path[3..], "\\/");
    while (parts.next()) |part| {
        if (part.len == 0 or part[part.len - 1] == '.' or part[part.len - 1] == ' ' or deviceName(part)) return null;
    }
    const dot = std.mem.lastIndexOfScalar(u8, path, '.') orelse return null;
    const ext = path[dot..];
    for ([_][]const u8{ ".txt", ".md", ".markdown", ".log", ".pdf", ".html", ".htm", ".json", ".yaml", ".yml", ".toml", ".ini", ".zig", ".swift", ".c", ".h", ".cpp", ".rs", ".go", ".png", ".jpg", ".jpeg", ".gif", ".webp", ".mp4" }) |allowed| {
        if (std.ascii.eqlIgnoreCase(ext, allowed)) return path;
    }
    return null;
}

test "Ctrl keeps known protocols without handing arbitrary schemes or files to the shell" {
    try std.testing.expect(ctrlScheme("mailto:hello@example.test"));
    try std.testing.expect(ctrlScheme("ssh://example.test"));
    try std.testing.expect(!ctrlScheme("javascript:alert(1)"));
    try std.testing.expect(!ctrlScheme("file:///D:/run.cmd"));
    try std.testing.expect(!ctrlScheme("ssh:bad\x00host"));
}

test "web links require an HTTP authority, never a shell command or another protocol" {
    for ([_][]const u8{ "http://127.0.0.1:1/first", "HTTPS://example.test/a%20b#c", "http://[::1]/" }) |url|
        try std.testing.expect(isWeb(url));
    for ([_][]const u8{ "https://", "http:///x", "https://a\x00.exe", "https://ok/a\r\nb", "https://a b", "https://a\\b", "javascript:alert(1)", "shell:AppsFolder", "cmd.exe", "file:///D:/x.txt" }) |url|
        try std.testing.expect(!isWeb(url));
}

test "local documents: validate the decoded file URL, not the displayed label or encoded suffix" {
    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("C:\\My Files\\safe.md", document("file:///C:/My%20Files/safe.md", &buf).?);
    try std.testing.expectEqualStrings("D:\\test.TXT", document("D:\\test.TXT", &buf).?);
    try std.testing.expectEqualStrings("d:/src/file.zig", document("d:/src/file.zig", &buf).?);
    for ([_][]const u8{
        "note.md",                      "C:note.md",                    "\\\\host\\share\\a.txt",       "\\\\?\\C:\\a.txt",      "\\\\.\\C:\\a.txt",
        "C:\\name.exe:data.txt",        "C:\\evil.cmd",                 "C:\\look.txt.lnk",             "C:\\evil.exe\x00.txt",  "C:\\nul.txt",
        "C:\\COM1.md",                  "D:/dir./test.txt",             "D:/a?.txt",                    "D:/dir/../test.txt",    "D:/dir//a.md",
        "file://host/share/test.txt",   "file:///C:/bad%00.txt",        "file:///C:/test.exe%3Adoc.md", "file:///C:/test%2Eexe", "file:///C:/dir/%2e%2e/test.txt",
        "file:///C:/test.cmd#fake.txt", "file:///C:/test.cmd?fake.txt",
    }) |raw| try std.testing.expect(document(raw, &buf) == null);
}
