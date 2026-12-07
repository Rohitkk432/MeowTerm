//! The built-in colour theme "MeowTerm" (Tuxedo teal). It is the default theme and needs no themes folder: the colours live
//! in this file, and `config` writes them to a theme file in MeowTerm's own support folder, which Ghostty reads by path.
//! A theme only supplies colours. Radii, spacing, type, shadows and motion are fixed in ui/look.zig.
const std = @import("std");
const tl = @import("themelist.zig");

pub const name = tl.default_theme;

const Rgb = tl.Rgb;

fn c(v: u24) Rgb {
    return .{ .r = @intCast(v >> 16), .g = @intCast((v >> 8) & 0xff), .b = @intCast(v & 0xff) };
}

/// Terminal colours: a deep graphite background, the teal accent as ANSI 6 and 14, state colours as in the chrome palette.
pub const theme = tl.Theme{
    .bg = c(0x1e2428),
    .fg = c(0xe6e9ee),
    .ansi = .{
        c(0x2b3338), c(0xd06c6c), c(0x8fbf7f), c(0xe5c07b), c(0x6fa8dc), c(0xc58fd6), c(0x4bbfb0), c(0xc5ccd3),
        c(0x5a6670), c(0xe08585), c(0xa5d395), c(0xf0d28f), c(0x8bbde8), c(0xd8a6e6), c(0x6fd6c8), c(0xf2f5f7),
    },
};

pub const cursor = c(0x4bbfb0);
pub const selection_bg = c(0x2f5550);

/// The theme as a Ghostty theme file.
pub fn fileText(buf: []u8) ?[]const u8 {
    var w = std.Io.Writer.fixed(buf);
    printFile(&w) catch return null;
    return w.buffered();
}

fn hex(r: Rgb) [7]u8 {
    var o: [7]u8 = undefined;
    _ = std.fmt.bufPrint(&o, "#{x:0>2}{x:0>2}{x:0>2}", .{ r.r, r.g, r.b }) catch unreachable;
    return o;
}

fn printFile(w: *std.Io.Writer) !void {
    try w.print("background = {s}\nforeground = {s}\ncursor-color = {s}\nselection-background = {s}\nselection-foreground = {s}\n", .{ hex(theme.bg), hex(theme.fg), hex(cursor), hex(selection_bg), hex(theme.fg) });
    for (theme.ansi, 0..) |a, i| try w.print("palette = {d}={s}\n", .{ i, hex(a) });
}

/// Finds the file of a custom theme by name (ghostty needs a path for it), or null when there is none of that name.
pub const Lookup = *const fn (name: []const u8, buf: []u8) ?[]const u8;

/// What `theme = ...` should say for the saved or previewed `value` (a name or a `light:A,dark:B` pair): the built-in name
/// becomes `file`, the path of the generated theme file; a custom theme becomes the path `lookup` gives; every other name is
/// left for Ghostty to find in its own folders.
pub fn resolve(out: []u8, value: []const u8, file: []const u8, lookup: ?Lookup) ?[]const u8 {
    var b1: [700]u8 = undefined;
    var b2: [700]u8 = undefined;
    if (tl.parsePair(value)) |p| {
        return std.fmt.bufPrint(out, "light:{s},dark:{s}", .{ pick(p.light, file, lookup, &b1), pick(p.dark, file, lookup, &b2) }) catch null;
    }
    const s = pick(value, file, lookup, &b1);
    if (s.len > out.len) return null;
    @memcpy(out[0..s.len], s);
    return out[0..s.len];
}

fn pick(n: []const u8, file: []const u8, lookup: ?Lookup, buf: []u8) []const u8 {
    if (std.mem.eql(u8, n, name)) return file;
    if (lookup) |f| if (f(n, buf)) |p| return p;
    return n;
}

/// The saved theme, or the built-in default when none is saved.
pub fn effective(saved: ?[]const u8) []const u8 {
    return saved orelse name;
}

test "the built-in theme file parses back to the same colours" {
    var buf: [1024]u8 = undefined;
    const text = fileText(&buf).?;
    const t = tl.parseTheme(text);
    try std.testing.expectEqual(theme.bg, t.bg);
    try std.testing.expectEqual(theme.fg, t.fg);
    for (theme.ansi, t.ansi) |a, b| try std.testing.expectEqual(a, b);
}

test "MeowTerm is the default theme and resolves with no themes folder" {
    try std.testing.expectEqualStrings("MeowTerm", effective(null));
    try std.testing.expectEqualStrings("Nord", effective("Nord"));
    var out: [200]u8 = undefined;
    // The saved name becomes the generated file's path; nothing is looked up in a themes folder.
    try std.testing.expectEqualStrings("/s/MeowTerm.theme", resolve(&out, "MeowTerm", "/s/MeowTerm.theme", null).?);
    try std.testing.expectEqualStrings("Nord", resolve(&out, "Nord", "/s/MeowTerm.theme", null).?);
    try std.testing.expectEqualStrings("light:Nord,dark:/s/MeowTerm.theme", resolve(&out, "light:Nord,dark:MeowTerm", "/s/MeowTerm.theme", null).?);
}
