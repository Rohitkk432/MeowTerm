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

/// ANSI colours for the light halves: each reads at 4.5 or better on the light cards, except the two whites.
const light_ansi = [16]Rgb{
    c(0x2a3038), c(0xb3261e), c(0x2e6b34), c(0x80560a), c(0x2f5bb7), c(0x7d3f98), c(0x0b6a66), c(0x5b6577),
    c(0x4d5665), c(0xc0362d), c(0x27713a), c(0x855a00), c(0x2856c4), c(0x8a3fa8), c(0x00696a), c(0x3d4658),
};

/// Chrome colours of one half of a built-in pair (ui/theme.zig `paint` lays them over the derived palette).
pub const Chrome = struct { ground: Rgb, surface: Rgb, raised: Rgb, hover: Rgb, secondary: Rgb, tertiary: Rgb, accent: Rgb, accent_fg: Rgb, working: Rgb, warning: Rgb, success: Rgb, danger: Rgb };
pub const Variant = struct { t: tl.Theme, cursor: Rgb, selection: Rgb, chrome: Chrome };
pub const Pair = struct {
    name: []const u8,
    dark: Variant,
    light: Variant,

    pub fn half(self: *const Pair, dark: bool) *const Variant {
        return if (dark) &self.dark else &self.light;
    }
};

/// The four built-in pairs. The first is the default of an install that saved no theme.
pub const pairs = [_]Pair{
    .{
        .name = "Midnight Ink",
        .dark = .{ .t = .{ .bg = c(0x151a24), .fg = c(0xe8ecf6), .ansi = theme.ansi }, .cursor = c(0x7aa2ff), .selection = c(0x2a3a66), .chrome = .{ .ground = c(0x0d1017), .surface = c(0x181e2b), .raised = c(0x232c3f), .hover = c(0x1d2433), .secondary = c(0xaeb7cb), .tertiary = c(0x8f99b0), .accent = c(0x7aa2ff), .accent_fg = c(0x0b1412), .working = c(0x7aa2ff), .warning = c(0xf2c36b), .success = c(0x7fd69a), .danger = c(0xff7f93) } },
        .light = .{ .t = .{ .bg = c(0xffffff), .fg = c(0x161a22), .ansi = light_ansi }, .cursor = c(0x2f5bd8), .selection = c(0xc9d6f7), .chrome = .{ .ground = c(0xeef0f4), .surface = c(0xf3f4f8), .raised = c(0xffffff), .hover = c(0xe3e7ef), .secondary = c(0x3d4658), .tertiary = c(0x5b6577), .accent = c(0x2f5bd8), .accent_fg = c(0xffffff), .working = c(0x2f5bd8), .warning = c(0x8a5a00), .success = c(0x12704f), .danger = c(0xc62828) } },
    },
    .{
        .name = "Tuxedo",
        .dark = .{ .t = .{ .bg = c(0x121c1b), .fg = c(0xe6f0ee), .ansi = theme.ansi }, .cursor = c(0x5cc8bb), .selection = c(0x1f4a45), .chrome = .{ .ground = c(0x0c1413), .surface = c(0x162322), .raised = c(0x1e2f2d), .hover = c(0x192827), .secondary = c(0xa9bcb9), .tertiary = c(0x869b97), .accent = c(0x5cc8bb), .accent_fg = c(0x06201d), .working = c(0x8ab4ff), .warning = c(0xf0c27a), .success = c(0x8fd694), .danger = c(0xff8a8f) } },
        .light = .{ .t = .{ .bg = c(0xfbfdfd), .fg = c(0x13282b), .ansi = light_ansi }, .cursor = c(0x00685e), .selection = c(0xbfe0da), .chrome = .{ .ground = c(0xe4eeec), .surface = c(0xeff6f5), .raised = c(0xffffff), .hover = c(0xd6e5e2), .secondary = c(0x3b5254), .tertiary = c(0x546a6b), .accent = c(0x00685e), .accent_fg = c(0xffffff), .working = c(0x2f5bd8), .warning = c(0x85560a), .success = c(0x1c7040), .danger = c(0xb3303c) } },
    },
    .{
        .name = "Apricot",
        .dark = .{ .t = .{ .bg = c(0x1e1916), .fg = c(0xf5ece4), .ansi = theme.ansi }, .cursor = c(0xf0a868), .selection = c(0x4d3320), .chrome = .{ .ground = c(0x161210), .surface = c(0x26201b), .raised = c(0x332a24), .hover = c(0x2a231e), .secondary = c(0xc9b8a9), .tertiary = c(0xa69486), .accent = c(0xf0a868), .accent_fg = c(0x241405), .working = c(0x8ab4ff), .warning = c(0xf5d36a), .success = c(0x9fd08c), .danger = c(0xff8c80) } },
        .light = .{ .t = .{ .bg = c(0xfffaf3), .fg = c(0x2a1c12), .ansi = light_ansi }, .cursor = c(0xa2470f), .selection = c(0xf0d3b0), .chrome = .{ .ground = c(0xf3e6d6), .surface = c(0xfaf0e3), .raised = c(0xffffff), .hover = c(0xead9c4), .secondary = c(0x5e4838), .tertiary = c(0x75604f), .accent = c(0xa2470f), .accent_fg = c(0xffffff), .working = c(0x2f5bd8), .warning = c(0x7a5a00), .success = c(0x3d6b2c), .danger = c(0xb3261e) } },
    },
    .{
        .name = "Merle",
        .dark = .{ .t = .{ .bg = c(0x1c1720), .fg = c(0xf0e9f3), .ansi = theme.ansi }, .cursor = c(0xc9a0dc), .selection = c(0x46305a), .chrome = .{ .ground = c(0x141016), .surface = c(0x241d29), .raised = c(0x30273a), .hover = c(0x282030), .secondary = c(0xbeb0c6), .tertiary = c(0xa294ab), .accent = c(0xc9a0dc), .accent_fg = c(0x1f1026), .working = c(0x8ab4ff), .warning = c(0xf0c478), .success = c(0x92d3a4), .danger = c(0xff8aa0) } },
        .light = .{ .t = .{ .bg = c(0xfdfbfe), .fg = c(0x241a2a), .ansi = light_ansi }, .cursor = c(0x79418f), .selection = c(0xe2cdea), .chrome = .{ .ground = c(0xebe4ee), .surface = c(0xf5f0f7), .raised = c(0xffffff), .hover = c(0xdfd4e4), .secondary = c(0x4f4159), .tertiary = c(0x685a72), .accent = c(0x79418f), .accent_fg = c(0xffffff), .working = c(0x2f5bd8), .warning = c(0x80560b), .success = c(0x25704a), .danger = c(0xb52a4a) } },
    },
};

pub fn pairNamed(n: []const u8) ?*const Pair {
    for (&pairs) |*p| if (std.mem.eql(u8, p.name, n)) return p;
    return null;
}

/// The pair in effect for the saved or previewed `value` (null: nothing saved). `follow` is the older light/dark pair setting:
/// it names two themes of the user's own, so no built-in pair applies (R4-1).
pub fn activePair(value: ?[]const u8, ink_enabled: bool, follow: bool) ?*const Pair {
    if (value) |v| return pairNamed(v);
    return if (ink_enabled and !follow) &pairs[0] else null;
}

/// "Tuxedo Light" or "Tuxedo Dark": the name one half goes by in a Ghostty `light:A,dark:B` line.
pub fn halfNamed(n: []const u8) ?*const Variant {
    for (&pairs) |*p| {
        if (!std.mem.startsWith(u8, n, p.name)) continue;
        const rest = n[p.name.len..];
        if (std.mem.eql(u8, rest, " Light")) return &p.light;
        if (std.mem.eql(u8, rest, " Dark")) return &p.dark;
    }
    return null;
}

pub const Mode = @import("../app/config.zig").ThemeMode;

/// The Ghostty value for a pair: both halves when the system decides, else the chosen one.
pub fn pairValue(buf: []u8, p: *const Pair, mode: Mode) ?[]const u8 {
    return switch (mode) {
        .system => std.fmt.bufPrint(buf, "light:{s} Light,dark:{s} Dark", .{ p.name, p.name }) catch null,
        .light => std.fmt.bufPrint(buf, "{s} Light", .{p.name}) catch null,
        .dark => std.fmt.bufPrint(buf, "{s} Dark", .{p.name}) catch null,
    };
}

/// One half as a Ghostty theme file.
pub fn variantText(buf: []u8, v: *const Variant) ?[]const u8 {
    var w = std.Io.Writer.fixed(buf);
    printColours(&w, v.t, v.cursor, v.selection) catch return null;
    return w.buffered();
}

/// The theme as a Ghostty theme file.
pub fn fileText(buf: []u8) ?[]const u8 {
    var w = std.Io.Writer.fixed(buf);
    printColours(&w, theme, cursor, selection_bg) catch return null;
    return w.buffered();
}

fn hex(r: Rgb) [7]u8 {
    var o: [7]u8 = undefined;
    _ = std.fmt.bufPrint(&o, "#{x:0>2}{x:0>2}{x:0>2}", .{ r.r, r.g, r.b }) catch unreachable;
    return o;
}

fn printColours(w: *std.Io.Writer, t: tl.Theme, cur: Rgb, sel: Rgb) !void {
    try w.print("background = {s}\nforeground = {s}\ncursor-color = {s}\nselection-background = {s}\nselection-foreground = {s}\n", .{ hex(t.bg), hex(t.fg), hex(cur), hex(sel), hex(t.fg) });
    for (t.ansi, 0..) |a, i| try w.print("palette = {d}={s}\n", .{ i, hex(a) });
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
pub fn effective(saved: ?[]const u8, ink_enabled: bool) []const u8 {
    return saved orelse if (ink_enabled) pairs[0].name else name;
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
    try std.testing.expectEqualStrings("MeowTerm", effective(null, false));
    try std.testing.expectEqualStrings("Nord", effective("Nord", true));
    var out: [200]u8 = undefined;
    // The saved name becomes the generated file's path; nothing is looked up in a themes folder.
    try std.testing.expectEqualStrings("/s/MeowTerm.theme", resolve(&out, "MeowTerm", "/s/MeowTerm.theme", null).?);
    try std.testing.expectEqualStrings("Nord", resolve(&out, "Nord", "/s/MeowTerm.theme", null).?);
    try std.testing.expectEqualStrings("light:Nord,dark:/s/MeowTerm.theme", resolve(&out, "light:Nord,dark:MeowTerm", "/s/MeowTerm.theme", null).?);
}

test "the default pair applies only without a saved theme" {
    try std.testing.expectEqualStrings("Midnight Ink", activePair(null, true, false).?.name);
    try std.testing.expectEqualStrings("Tuxedo", activePair("Tuxedo", true, false).?.name);
    try std.testing.expect(activePair("MeowTerm", true, false) == null);
    try std.testing.expect(activePair("Nord", true, false) == null);
    try std.testing.expect(activePair(null, false, false) == null);
    try std.testing.expect(activePair(null, true, true) == null);
}

test "each half has a name, a file and readable colours" {
    var b: [200]u8 = undefined;
    try std.testing.expectEqualStrings("light:Merle Light,dark:Merle Dark", pairValue(&b, pairNamed("Merle").?, .system).?);
    try std.testing.expectEqualStrings("Apricot Light", pairValue(&b, pairNamed("Apricot").?, .light).?);
    try std.testing.expect(halfNamed("Tuxedo Light").? == &pairNamed("Tuxedo").?.light);
    try std.testing.expect(halfNamed("Tuxedo") == null);
    for (&pairs) |*p| for ([_]bool{ true, false }) |dark| {
        const v = p.half(dark);
        var fb: [1024]u8 = undefined;
        const t = tl.parseTheme(variantText(&fb, v).?);
        try std.testing.expectEqual(v.t.bg, t.bg);
        try std.testing.expectEqual(v.t.fg, t.fg);
        const k = v.chrome;
        for ([_]Rgb{ v.t.bg, k.ground }) |bg| {
            for ([_]Rgb{ v.t.fg, k.secondary, k.tertiary, k.accent, k.working, k.warning, k.success, k.danger }) |fg| try std.testing.expect(contrast(fg, bg) >= 4.5);
        }
        try std.testing.expect(contrast(k.tertiary, k.raised) >= 4.5);
        try std.testing.expect(contrast(k.accent_fg, k.accent) >= 4.5);
        if (!dark) for (v.t.ansi) |a| try std.testing.expect(contrast(a, v.t.bg) >= 4.5);
    };
}

fn contrast(a: Rgb, b: Rgb) f64 {
    const x = lum(a);
    const y = lum(b);
    return (@max(x, y) + 0.05) / (@min(x, y) + 0.05);
}

fn lum(r: Rgb) f64 {
    return 0.2126 * lin(r.r) + 0.7152 * lin(r.g) + 0.0722 * lin(r.b);
}

fn lin(v8: u8) f64 {
    const v = @as(f64, @floatFromInt(v8)) / 255;
    return if (v <= 0.03928) v / 12.92 else std.math.pow(f64, (v + 0.055) / 1.055, 2.4);
}
