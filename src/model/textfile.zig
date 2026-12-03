//! A file as the editor opens it (R5, after Kore's `TextFile.swift`): its text with line endings made
//! `\n`, and what is needed to write it back the way it was (line endings, byte order mark). Files that
//! are not text, or too large to edit, say so. Reads go through libc (`agent/fsutil.zig`). Pure Zig.
const std = @import("std");
const fsutil = @import("../agent/fsutil.zig");

/// Text files up to this size open in the editor (Kore `TextFile.editLimit`).
pub const edit_limit: u64 = 5 * 1024 * 1024;

pub const Content = enum { text, binary, too_large, missing, unreadable };
pub const LineEnding = enum { lf, crlf };
/// How a file is stored (Kore `TextFile.encoding`): UTF-8, UTF-16 with a byte order mark, or ISO Latin-1.
pub const Encoding = enum {
    utf8,
    utf16le,
    utf16be,
    latin1,

    pub fn label(self: Encoding) []const u8 {
        return switch (self) {
            .utf8 => "UTF-8",
            .utf16le => "UTF-16 LE",
            .utf16be => "UTF-16 BE",
            .latin1 => "ISO Latin 1",
        };
    }
};
pub const Indent = union(enum) {
    tabs,
    spaces: u8,

    pub fn width(self: Indent) usize {
        return switch (self) {
            .tabs => 4,
            .spaces => |n| n,
        };
    }

    pub fn label(self: Indent, buf: []u8) []const u8 {
        return switch (self) {
            .tabs => "Tabs",
            .spaces => |n| std.fmt.bufPrint(buf, "Spaces: {d}", .{n}) catch "Spaces",
        };
    }
};

/// Which view shows a file.
pub const Viewer = enum { editor, image, pdf, media };

pub const Loaded = struct {
    content: Content,
    /// Owned, line endings normalised to `\n`. Empty unless `content` is `.text`.
    text: []u8 = &.{},
    line_ending: LineEnding = .lf,
    bom: bool = false,
    encoding: Encoding = .utf8,
    indent: Indent = .{ .spaces = 4 },
    size: u64 = 0,
    mtime: i64 = 0,

    pub fn deinit(self: *Loaded, gpa: std.mem.Allocator) void {
        gpa.free(self.text);
        self.text = &.{};
    }
};

fn extLower(name: []const u8, buf: []u8) []const u8 {
    const ext = std.fs.path.extension(name);
    if (ext.len < 2 or ext.len - 1 > buf.len) return "";
    return std.ascii.lowerString(buf, ext[1..]);
}

fn inList(list: []const u8, word: []const u8) bool {
    if (word.len == 0) return false;
    var it = std.mem.tokenizeScalar(u8, list, ' ');
    while (it.next()) |x| if (std.mem.eql(u8, x, word)) return true;
    return false;
}

pub fn isImage(name: []const u8) bool {
    var b: [16]u8 = undefined;
    return inList("png jpg jpeg gif heic webp icns tiff tif bmp ico", extLower(name, &b));
}

pub fn isPdf(name: []const u8) bool {
    var b: [16]u8 = undefined;
    return inList("pdf", extLower(name, &b));
}

pub fn isMedia(name: []const u8) bool {
    var b: [16]u8 = undefined;
    return inList("mp4 mov m4v mp3 m4a wav aac aiff", extLower(name, &b));
}

/// The view for a file name before it is read: images, PDF and media have their own; the rest is
/// the editor, which falls back to hex when the bytes are not text.
pub fn viewerFor(name: []const u8) Viewer {
    if (isImage(name)) return .image;
    if (isPdf(name)) return .pdf;
    if (isMedia(name)) return .media;
    return .editor;
}

/// The SF Symbol of a file family (Kore `FileIcon.symbol`): one monochrome glyph per family.
pub fn symbolFor(name: []const u8, is_folder: bool) [:0]const u8 {
    if (is_folder) return "folder";
    var lb: [64]u8 = undefined;
    const lower = if (name.len <= lb.len) std.ascii.lowerString(&lb, name) else name;
    if (std.mem.endsWith(u8, lower, ".lock") or std.mem.endsWith(u8, lower, ".resolved")) return "lock";
    var b: [16]u8 = undefined;
    const e = extLower(name, &b);
    if (inList("swift", e)) return "swift";
    if (inList("md markdown txt rtf mdx", e)) return "doc.text";
    if (inList("json js mjs cjs ts jsx tsx css scss jsonc", e)) return "curlybraces";
    if (inList("html htm xml svg plist py rb go rs c h cc cpp hpp m mm java kt php lua sql vue svelte zig", e)) return "chevron.left.forwardslash.chevron.right";
    if (inList("sh zsh bash fish command", e)) return "terminal";
    if (inList("yml yaml toml ini env cfg conf", e)) return "gearshape";
    if (isImage(name)) return "photo";
    if (isPdf(name)) return "doc.richtext";
    if (std.mem.startsWith(u8, lower, ".")) return "gearshape";
    if (std.mem.eql(u8, lower, "makefile") or std.mem.eql(u8, lower, "dockerfile")) return "terminal";
    return "doc";
}

/// Splits off a UTF-8 byte order mark. Null when the bytes are not text: a NUL byte early on, or invalid UTF-8.
/// UTF-8 only; `decodeAny` adds UTF-16 with a mark and the Latin-1 fallback.
pub fn decode(bytes: []const u8) ?struct { text: []const u8, bom: bool } {
    var b = bytes;
    var bom = false;
    if (b.len >= 3 and b[0] == 0xEF and b[1] == 0xBB and b[2] == 0xBF) {
        b = b[3..];
        bom = true;
    }
    // A NUL in the first 8000 bytes makes it binary (Kore `TextFile.decode`); later ones are text.
    if (std.mem.indexOfScalar(u8, b[0..@min(b.len, 8000)], 0) != null) return null;
    if (!std.unicode.utf8ValidateSlice(b)) return null;
    return .{ .text = b, .bom = bom };
}

pub const Decoded = struct { text: []u8, encoding: Encoding, bom: bool };

/// Kore `TextFile.decode`: UTF-16 with a mark; else a NUL in the first 8000 bytes is binary (null); else UTF-8 with
/// or without a mark; else ISO Latin-1, which every byte string is. `text` is owned.
pub fn decodeAny(gpa: std.mem.Allocator, bytes: []const u8) !?Decoded {
    if (bytes.len >= 2 and ((bytes[0] == 0xFF and bytes[1] == 0xFE) or (bytes[0] == 0xFE and bytes[1] == 0xFF))) {
        const le = bytes[0] == 0xFF;
        const body = bytes[2..];
        if (body.len % 2 != 0) return null;
        const units = try gpa.alloc(u16, body.len / 2);
        defer gpa.free(units);
        for (units, 0..) |*x, i| x.* = std.mem.readInt(u16, body[i * 2 ..][0..2], if (le) .little else .big);
        const text = std.unicode.utf16LeToUtf8Alloc(gpa, units) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return null,
        };
        return .{ .text = text, .encoding = if (le) .utf16le else .utf16be, .bom = true };
    }
    if (std.mem.indexOfScalar(u8, bytes[0..@min(bytes.len, 8000)], 0) != null) return null;
    var b = bytes;
    var bom = false;
    if (b.len >= 3 and b[0] == 0xEF and b[1] == 0xBB and b[2] == 0xBF) {
        b = b[3..];
        bom = true;
    }
    if (std.unicode.utf8ValidateSlice(b)) return .{ .text = try gpa.dupe(u8, b), .encoding = .utf8, .bom = bom };
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    for (bytes) |c| {
        if (c < 0x80) try out.append(gpa, c) else {
            try out.append(gpa, 0xC0 | (c >> 6));
            try out.append(gpa, 0x80 | (c & 0x3F));
        }
    }
    return .{ .text = try out.toOwnedSlice(gpa), .encoding = .latin1, .bom = false };
}

/// Tabs when most indented lines start with a tab, else the commonest step among space indents (2, 4 or 8).
pub fn detectIndent(text: []const u8) Indent {
    var tabs: usize = 0;
    var spaces: usize = 0;
    var steps: [9]usize = @splat(0);
    var prev: usize = 0;
    var it = std.mem.splitScalar(u8, text, '\n');
    var seen: usize = 0;
    while (it.next()) |line| {
        seen += 1;
        if (seen > 2000) break;
        if (line.len == 0) continue;
        if (line[0] == '\t') {
            tabs += 1;
            continue;
        }
        var n: usize = 0;
        while (n < line.len and line[n] == ' ') n += 1;
        if (n == line.len) continue;
        if (n > 0) spaces += 1;
        if (n > prev and n - prev <= 8) steps[n - prev] += 1;
        prev = n;
    }
    if (tabs > spaces) return .tabs;
    var best: usize = 4;
    var best_n: usize = 0;
    for ([_]usize{ 2, 4, 8 }) |w| if (steps[w] > best_n) {
        best = w;
        best_n = steps[w];
    };
    return .{ .spaces = @intCast(best) };
}

/// Reads a file for the editor.
pub fn read(gpa: std.mem.Allocator, path: [:0]const u8) Loaded {
    return readLimit(gpa, path, edit_limit);
}

/// Reads a file up to `limit` bytes: the editor's own limit, or a renderer's larger one (Kore `Limit`).
pub fn readLimit(gpa: std.mem.Allocator, path: [:0]const u8, limit: u64) Loaded {
    const st = fsutil.stat(path) orelse return .{ .content = .missing };
    var out = Loaded{ .content = .text, .size = st.size, .mtime = st.mtime };
    if (st.is_dir) {
        out.content = .unreadable;
        return out;
    }
    if (st.size > limit) {
        out.content = .too_large;
        return out;
    }
    const data = fsutil.readFile(gpa, path, limit + 1) orelse {
        out.content = .unreadable;
        return out;
    };
    defer gpa.free(data);
    const d = (decodeAny(gpa, data) catch {
        out.content = .unreadable;
        return out;
    }) orelse {
        out.content = .binary;
        return out;
    };
    defer gpa.free(d.text);
    const crlf = std.mem.indexOf(u8, d.text, "\r\n") != null;
    out.text = normalise(gpa, d.text, crlf) catch {
        out.content = .unreadable;
        return out;
    };
    out.line_ending = if (crlf) .crlf else .lf;
    out.bom = d.bom;
    out.encoding = d.encoding;
    out.indent = detectIndent(out.text);
    return out;
}

fn normalise(gpa: std.mem.Allocator, text: []const u8, crlf: bool) ![]u8 {
    if (!crlf) return gpa.dupe(u8, text);
    var out = try std.ArrayList(u8).initCapacity(gpa, text.len);
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        if (text[i] == '\r' and i + 1 < text.len and text[i + 1] == '\n') continue;
        out.appendAssumeCapacity(text[i]);
    }
    return out.toOwnedSlice(gpa);
}

/// The bytes to write for `text`: its own line endings, encoding and byte order mark back. Null when the
/// text cannot be stored in a Latin-1 file any more (Kore: `data(using:)` is nil and the save fails).
pub fn encodeAs(gpa: std.mem.Allocator, text: []const u8, le: LineEnding, bom: bool, enc: Encoding) !?[]u8 {
    var utf8: std.ArrayList(u8) = .empty;
    defer utf8.deinit(gpa);
    for (text) |c| {
        if (c == '\n' and le == .crlf) try utf8.append(gpa, '\r');
        try utf8.append(gpa, c);
    }
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    switch (enc) {
        .utf8 => {
            if (bom) try out.appendSlice(gpa, "\xEF\xBB\xBF");
            try out.appendSlice(gpa, utf8.items);
        },
        .utf16le, .utf16be => {
            const order: std.builtin.Endian = if (enc == .utf16le) .little else .big;
            const units = try std.unicode.utf8ToUtf16LeAlloc(gpa, utf8.items);
            defer gpa.free(units);
            var two: [2]u8 = undefined;
            std.mem.writeInt(u16, &two, 0xFEFF, order);
            try out.appendSlice(gpa, &two);
            for (units) |x| {
                std.mem.writeInt(u16, &two, x, order);
                try out.appendSlice(gpa, &two);
            }
        },
        .latin1 => {
            var view = try std.unicode.Utf8View.init(utf8.items);
            var it = view.iterator();
            while (it.nextCodepoint()) |cp| {
                if (cp > 0xFF) {
                    out.deinit(gpa);
                    return null;
                }
                try out.append(gpa, @intCast(cp));
            }
        },
    }
    return try out.toOwnedSlice(gpa);
}

pub fn encode(gpa: std.mem.Allocator, text: []const u8, le: LineEnding, bom: bool) ![]u8 {
    return (try encodeAs(gpa, text, le, bom, .utf8)).?;
}

/// Writes through a temporary file and a rename, so a crash leaves the old or the new file whole.
pub fn writeAs(gpa: std.mem.Allocator, path: [:0]const u8, text: []const u8, le: LineEnding, bom: bool, enc: Encoding) bool {
    const bytes = (encodeAs(gpa, text, le, bom, enc) catch return false) orelse return false;
    defer gpa.free(bytes);
    return fsutil.writeAtomic(path, bytes);
}

pub fn write(gpa: std.mem.Allocator, path: [:0]const u8, text: []const u8, le: LineEnding, bom: bool) bool {
    return writeAs(gpa, path, text, le, bom, .utf8);
}

/// A hex dump line for the binary viewer: offset, sixteen bytes, ASCII. `buf` must hold 80 bytes.
pub fn hexLine(offset: usize, bytes: []const u8, buf: []u8) []const u8 {
    var n: usize = 0;
    const head = std.fmt.bufPrint(buf, "{x:0>8}  ", .{offset}) catch return "";
    n = head.len;
    for (0..16) |i| {
        if (i < bytes.len) {
            const h = std.fmt.bufPrint(buf[n..], "{x:0>2} ", .{bytes[i]}) catch return buf[0..n];
            n += h.len;
        } else {
            @memcpy(buf[n..][0..3], "   ");
            n += 3;
        }
        if (i == 7) {
            buf[n] = ' ';
            n += 1;
        }
    }
    buf[n] = ' ';
    n += 1;
    for (bytes[0..@min(bytes.len, 16)]) |c| {
        buf[n] = if (c >= 0x20 and c < 0x7f) c else '.';
        n += 1;
    }
    return buf[0..n];
}

// Tests

test "decode finds text, a byte order mark and binary" {
    const t = decode("\xEF\xBB\xBFhello").?;
    try std.testing.expect(t.bom);
    try std.testing.expectEqualStrings("hello", t.text);
    try std.testing.expect(decode("a\x00b") == null);
    var late: [8002]u8 = @splat('a');
    late[8000] = 0;
    try std.testing.expect(decode(&late) != null); // a NUL past the first 8000 bytes
    try std.testing.expect(decode("\xFF\xFE") == null);
    try std.testing.expect(!decode("plain").?.bom);
}

test "indent detection" {
    try std.testing.expectEqual(Indent.tabs, detectIndent("a\n\tb\n\t\tc\n"));
    try std.testing.expectEqual(Indent{ .spaces = 2 }, detectIndent("a\n  b\n    c\n  d\n"));
    try std.testing.expectEqual(Indent{ .spaces = 4 }, detectIndent("a\n    b\n        c\n"));
    try std.testing.expectEqual(Indent{ .spaces = 4 }, detectIndent("no indent at all\n"));
}

test "read and write keep CRLF and the byte order mark" {
    const gpa = std.testing.allocator;
    var db: [100]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&db, "/tmp/mt-textfile-{d}.txt", .{std.c.getpid()}, 0);
    defer _ = std.c.unlink(path);
    try std.testing.expect(write(gpa, path, "one\ntwo\n", .crlf, true));
    var l = read(gpa, path);
    defer l.deinit(gpa);
    try std.testing.expectEqual(Content.text, l.content);
    try std.testing.expectEqualStrings("one\ntwo\n", l.text);
    try std.testing.expectEqual(LineEnding.crlf, l.line_ending);
    try std.testing.expect(l.bom);
    const raw = fsutil.readFile(gpa, path, 100).?;
    defer gpa.free(raw);
    try std.testing.expectEqualStrings("\xEF\xBB\xBFone\r\ntwo\r\n", raw);
}

test "read reports missing, binary and too large" {
    const gpa = std.testing.allocator;
    var l = read(gpa, "/tmp/mt-no-such-file-xyz");
    try std.testing.expectEqual(Content.missing, l.content);
    l.deinit(gpa);
    var db: [100]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&db, "/tmp/mt-textfile-bin-{d}", .{std.c.getpid()}, 0);
    defer _ = std.c.unlink(path);
    try std.testing.expect(fsutil.writeAtomic(path, "ab\x00cd"));
    var b = read(gpa, path);
    defer b.deinit(gpa);
    try std.testing.expectEqual(Content.binary, b.content);
}

test "viewer and symbol by name" {
    try std.testing.expectEqual(Viewer.image, viewerFor("a.PNG"));
    try std.testing.expectEqual(Viewer.pdf, viewerFor("a.pdf"));
    try std.testing.expectEqual(Viewer.media, viewerFor("clip.mov"));
    try std.testing.expectEqual(Viewer.editor, viewerFor("a.zig"));
    try std.testing.expectEqualStrings("curlybraces", symbolFor("a.json", false));
    try std.testing.expectEqualStrings("lock", symbolFor("Package.resolved", false));
    try std.testing.expectEqualStrings("gearshape", symbolFor(".gitignore", false));
    try std.testing.expectEqualStrings("folder", symbolFor("src", true));
}

test "hex line has offset, bytes and text" {
    var buf: [96]u8 = undefined;
    const line = hexLine(16, "AB\x01", &buf);
    try std.testing.expect(std.mem.startsWith(u8, line, "00000010  41 42 01 "));
    try std.testing.expect(std.mem.endsWith(u8, line, " AB."));
}

test "UTF-16 with a mark and Latin-1 read as text and write back as they were" {
    const gpa = std.testing.allocator;
    const le = "\xFF\xFEh\x00\xE9\x00\n\x00";
    const d = (try decodeAny(gpa, le)).?;
    defer gpa.free(d.text);
    try std.testing.expectEqualStrings("h\xC3\xA9\n", d.text);
    try std.testing.expectEqual(Encoding.utf16le, d.encoding);
    const back = (try encodeAs(gpa, d.text, .lf, d.bom, d.encoding)).?;
    defer gpa.free(back);
    try std.testing.expectEqualSlices(u8, le, back);
    const be = (try decodeAny(gpa, "\xFE\xFF\x00h\x00i")).?;
    defer gpa.free(be.text);
    try std.testing.expectEqualStrings("hi", be.text);
    try std.testing.expectEqual(Encoding.utf16be, be.encoding);
    // Latin-1: a lone 0xE9 is not UTF-8
    const l1 = (try decodeAny(gpa, "caf\xE9")).?;
    defer gpa.free(l1.text);
    try std.testing.expectEqualStrings("caf\xC3\xA9", l1.text);
    try std.testing.expectEqual(Encoding.latin1, l1.encoding);
    const out = (try encodeAs(gpa, l1.text, .lf, false, .latin1)).?;
    defer gpa.free(out);
    try std.testing.expectEqualStrings("caf\xE9", out);
    // a character beyond Latin-1 cannot be saved in the file
    try std.testing.expect((try encodeAs(gpa, "\xE2\x82\xAC", .lf, false, .latin1)) == null);
    // NUL early is still binary, and an odd UTF-16 body is binary
    try std.testing.expect((try decodeAny(gpa, "a\x00b")) == null);
    try std.testing.expect((try decodeAny(gpa, "\xFF\xFEa")) == null);
}
