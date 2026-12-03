//! Group icon images (R8, after the reference design's `TabGroupViews.swift:284-400`): an icon can be an image from a
//! file or from an http or https link. The bytes are copied into `GroupIcons/` in the support folder,
//! so a dead link keeps its icon. A group's icon string is then `img:<name>`. Pure: limits, name rules
//! and file type checks, with no file access.
const std = @import("std");

/// The reference design's limit: 5 MiB.
pub const max_bytes: usize = 5 << 20;
pub const prefix = "img:";
/// The reference design's message for a link that does not give an image.
pub const fetch_failed = "Couldn't fetch an image (http/https, under 5 MB)";
pub const file_failed = "Couldn't use that file as an icon (an image under 5 MB)";

pub const Kind = enum {
    png,
    jpeg,
    gif,
    webp,
    bmp,
    tiff,

    pub fn ext(self: Kind) []const u8 {
        return @tagName(self);
    }
};

pub const Error = error{ TooLarge, NotImage, BadUrl };

/// What the first bytes say the file is. Only these types are accepted.
pub fn sniff(b: []const u8) ?Kind {
    if (b.len >= 8 and std.mem.eql(u8, b[0..8], "\x89PNG\r\n\x1a\n")) return .png;
    if (b.len >= 3 and b[0] == 0xFF and b[1] == 0xD8 and b[2] == 0xFF) return .jpeg;
    if (b.len >= 6 and (std.mem.eql(u8, b[0..6], "GIF87a") or std.mem.eql(u8, b[0..6], "GIF89a"))) return .gif;
    if (b.len >= 12 and std.mem.eql(u8, b[0..4], "RIFF") and std.mem.eql(u8, b[8..12], "WEBP")) return .webp;
    if (b.len >= 2 and std.mem.eql(u8, b[0..2], "BM")) return .bmp;
    if (b.len >= 4 and (std.mem.eql(u8, b[0..4], "II*\x00") or std.mem.eql(u8, b[0..4], "MM\x00*"))) return .tiff;
    return null;
}

/// Size and type of downloaded or picked bytes.
pub fn check(b: []const u8) Error!Kind {
    if (b.len > max_bytes) return error.TooLarge;
    return sniff(b) orelse error.NotImage;
}

/// http or https, a host, no spaces or control characters, at most 2048 bytes.
pub fn validUrl(url: []const u8) bool {
    if (url.len == 0 or url.len > 2048) return false;
    const rest = if (std.mem.startsWith(u8, url, "https://")) url[8..] else if (std.mem.startsWith(u8, url, "http://")) url[7..] else return false;
    if (rest.len == 0 or rest[0] == '/') return false;
    for (url) |ch| if (ch <= 32 or ch == 127 or ch == '\'' or ch == '"' or ch == '\\' or ch == '`') return false;
    return true;
}

pub fn isImage(icon: []const u8) bool {
    return std.mem.startsWith(u8, icon, prefix) and validName(icon[prefix.len..]);
}

/// A stored file name: letters, digits, `-` and `.`, 3 to 40 bytes, no `..`. It never holds a `/`.
pub fn validName(n: []const u8) bool {
    if (n.len < 3 or n.len > 40) return false;
    if (std.mem.indexOf(u8, n, "..") != null or n[0] == '.') return false;
    for (n) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '.')) return false;
    return true;
}

/// The file name inside an `img:` icon string.
pub fn nameOf(icon: []const u8) ?[]const u8 {
    return if (isImage(icon)) icon[prefix.len..] else null;
}

/// `<16 hex digits>.<ext>` from random bytes.
pub fn makeName(buf: []u8, random: [8]u8, kind: Kind) []const u8 {
    const hex = std.fmt.bytesToHex(random, .lower);
    return std.fmt.bufPrint(buf, "{s}.{s}", .{ &hex, kind.ext() }) catch buf[0..0];
}

pub fn iconString(buf: []u8, name: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "{s}{s}", .{ prefix, name }) catch buf[0..0];
}

test "type sniffing accepts the image types and nothing else" {
    try std.testing.expectEqual(Kind.png, sniff("\x89PNG\r\n\x1a\n....").?);
    try std.testing.expectEqual(Kind.jpeg, sniff("\xFF\xD8\xFF\xE0").?);
    try std.testing.expectEqual(Kind.gif, sniff("GIF89a...").?);
    try std.testing.expectEqual(Kind.webp, sniff("RIFF\x00\x00\x00\x00WEBPVP8 ").?);
    try std.testing.expectEqual(Kind.tiff, sniff("II*\x00abc").?);
    try std.testing.expect(sniff("<html>") == null);
    try std.testing.expect(sniff("#!/bin/sh\n") == null);
    try std.testing.expect(sniff("") == null);
}

test "size limit is 5 MiB and a non-image is refused" {
    const a = std.testing.allocator;
    const big = try a.alloc(u8, max_bytes + 1);
    defer a.free(big);
    @memcpy(big[0..8], "\x89PNG\r\n\x1a\n");
    try std.testing.expectError(error.TooLarge, check(big));
    try std.testing.expectEqual(Kind.png, try check(big[0..max_bytes]));
    try std.testing.expectError(error.NotImage, check("plain text"));
}

test "links: only http and https, no shell metacharacters that would end a quote" {
    try std.testing.expect(validUrl("https://example.com/a.png?x=1&y=2"));
    try std.testing.expect(validUrl("http://localhost:8080/i"));
    try std.testing.expect(!validUrl("ftp://example.com/a.png"));
    try std.testing.expect(!validUrl("file:///etc/passwd"));
    try std.testing.expect(!validUrl("https://"));
    try std.testing.expect(!validUrl("https:///x"));
    try std.testing.expect(!validUrl("https://a.com/x y"));
    try std.testing.expect(!validUrl("https://a.com/'; rm x; '"));
    try std.testing.expect(!validUrl(""));
}

test "stored names cannot leave the icon folder" {
    var b: [40]u8 = undefined;
    const n = makeName(&b, .{ 1, 2, 3, 4, 5, 6, 7, 255 }, .png);
    try std.testing.expectEqualStrings("01020304050607ff.png", n);
    try std.testing.expect(validName(n));
    var ib: [60]u8 = undefined;
    const icon = iconString(&ib, n);
    try std.testing.expect(isImage(icon));
    try std.testing.expectEqualStrings(n, nameOf(icon).?);
    try std.testing.expect(!isImage("img:../../etc/passwd"));
    try std.testing.expect(!isImage("img:a/b.png"));
    try std.testing.expect(!isImage("img:"));
    try std.testing.expect(!isImage("🚀"));
    try std.testing.expect(!validName(".hidden"));
    try std.testing.expect(!validName("a..png"));
}
